import { createHash } from "node:crypto";
import type { PiiDetector, Span } from "./detectors.ts";
import { KeyMatcher } from "./key-matcher.ts";

/** One protected value and the placeholder the model sees instead. */
export type VaultEntry = {
  /** Empty once forgotten. */
  readonly value: string;
  readonly kind: string;
  readonly placeholder: string;
  /** The player who alone may see the value; everyone else sees the placeholder. */
  readonly owner?: string;
  /** Dropped for good: the placeholder stays, so its number is never given to another value. */
  readonly forgotten?: true;
  /**
   * Of a forgotten value: the SHA-256 of its key and how many words it has, so written out again
   * it is still hidden behind its old placeholder, without the vault keeping it.
   */
  readonly hash?: string;
  readonly words?: number;
  /**
   * Readable again (ADR 15): no longer hidden, but its placeholder, wherever it is still stored,
   * is put back in what the model sees.
   */
  readonly released?: true;
  /**
   * Another way the value behind this placeholder was written, such as `vegard` for `Vegard`: it
   * matches as that value and shares its owner and state, but comes back as written, so a round
   * trip gives the text back exactly. The model sees only the value's own placeholder (see
   * `Vault.redactForModel`), unless the spelling is of another kind: a user name is not a name.
   */
  readonly spellingOf?: string;
  /**
   * Hidden less widely than everywhere it is written, since it is everyday text elsewhere: "here"
   * only where a detector finds it (`PiiDetector.onlyHere`), "written" only written exactly so,
   * such as a player called "Bo". On a spelling, "written" hides that spelling too, where its
   * value is hidden less widely: the player "Bo" beside the user name in `/home/bo`.
   */
  readonly only?: "here" | "written";
};

/**
 * Placeholders look like `⟦EMAIL1⟧`, or `⟦PLACE:home⟧` for a value that has a name of its own: the
 * brackets never occur in prose, Markdown or JSON.
 */
export const PLACEHOLDER = /⟦([A-Z]+)(\d+|:[a-z0-9-]{1,24})⟧/g;
/** Longest placeholder text a stream may have cut in two: `⟦` + kind + number or name + `⟧`. */
export const MAX_PLACEHOLDER_LENGTH = 40;
/** What may follow the `:` of a named placeholder, before a `-2` that tells two apart. */
export const PLACEHOLDER_NAME = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const MAX_NAME_LENGTH = 20;

const WORD = /[\p{L}\p{N}_]/u;
/** How much text `Vault.redact` keeps the redaction of, in characters, between changes. */
const MAX_CACHED_CHARS = 4_000_000;
/** Kinds whose values may take a Norwegian possessive `s`, as in "Anns bil". */
const POSSESSIVE_KINDS = new Set(["NAME", "PLACE", "ORG", "ADDRESS"]);

/** Texts redacted with one set of detectors. */
type Redacted = {
  size: number;
  readonly texts: Map<string, string>;
  /** The same texts as the model sees them, spellings as one (see `redactForModel`). */
  readonly forModel: Map<string, string>;
};

/** The lookup key of a value: lower case, runs of whitespace as one space. */
export function vaultKey(value: string): string {
  return value.trim().toLowerCase().replace(/\s+/gu, " ");
}

/**
 * Stable placeholders for personal values. Append-only: a value keeps its placeholder for the
 * life of the assistant, so the model's view and provider prompt caches stay consistent.
 * Matching is case-insensitive and treats runs of whitespace alike; each other way a value is
 * written gets a placeholder of its own (a spelling, see `VaultEntry.spellingOf`), so rehydration
 * gives back exactly what was replaced.
 */
export class Vault {
  private readonly byKey = new Map<string, VaultEntry>();
  private readonly releasedByKey = new Map<string, VaultEntry>();
  private readonly forgottenByHash = new Map<string, VaultEntry>();
  /** How many words the forgotten values have, most first; undefined until needed. */
  private forgottenWords: number[] | undefined;
  private readonly byPlaceholder = new Map<string, VaultEntry>();
  /** Per placeholder of a value: its other spellings, by how they are written. */
  private readonly spellings = new Map<string, Map<string, VaultEntry>>();
  private readonly counters = new Map<string, number>();
  private unsaved: VaultEntry[] = [];
  private matcher: KeyMatcher | undefined;
  /** Per viewer: what matches the values others own, null when there are none. */
  private readonly hiddenFrom = new Map<string | undefined, KeyMatcher | null>();
  private changes = 0;
  /**
   * Texts redacted since the vault last changed, with the detectors they were redacted with: each
   * request redacts the whole history again, and until the vault changes the result is the same.
   * `pnpm -C packages/core bench:redaction`, 200 messages (117k characters) and 10k values: 2.3 s
   * a request with one alternation regex, 18 ms with the trie, under 0.1 ms from here.
   */
  private redacted = {
    version: -1,
    byDetectors: new Map<readonly PiiDetector[], Redacted>(),
  };

  constructor(entries: readonly VaultEntry[] = []) {
    for (const entry of entries) this.insert(entry);
  }

  get entries(): readonly VaultEntry[] {
    return [...this.byPlaceholder.values()];
  }

  /** Goes up with every change, so what was shown to someone can be worked out again. */
  get version(): number {
    return this.changes;
  }

  /** Entries added or changed since the last `takeUnsaved()`, for the caller to persist by placeholder. */
  takeUnsaved(): VaultEntry[] {
    const unsaved = this.unsaved;
    this.unsaved = [];
    return unsaved;
  }

  /** Restores entries that failed to persist, so the next save retries them. */
  returnUnsaved(entries: readonly VaultEntry[]): void {
    this.unsaved = [...entries, ...this.unsaved];
  }

  /**
   * Protects a value the detectors would not find, such as a person's name, and gives its
   * placeholder as written (see `VaultEntry.spellingOf`). With `owner`, the value is that player's
   * alone from now on, also where it was shown before; a value someone else owns stays theirs.
   * `only` limits where it is hidden (see `VaultEntry.only`); a value hidden everywhere stays so.
   */
  protect(value: string, kind: string, owner?: string, only?: VaultEntry["only"]): string {
    const trimmed = value.trim();
    // One letter or digit hidden everywhere would take texts apart; hidden here only, an age may be one.
    if (trimmed.length < (only === "here" ? 1 : 2))
      throw new Error("Refusing to protect a value shorter than two characters");
    if (!/^[A-Z]+$/.test(kind))
      throw new Error(`Placeholder kind must be upper-case letters, got "${kind}"`);
    // Protected again on purpose, such as a place someone is back at: kept once more, under a
    // new placeholder, and the forgotten one no longer stands for it.
    const forgotten = this.forgottenByHash.get(hashOf(trimmed));
    if (forgotten !== undefined) {
      const { hash: _, words: __, ...tombstone } = forgotten;
      this.insert(tombstone);
      this.unsaved.push(tombstone);
    }
    const released = this.releasedByKey.get(vaultKey(trimmed));
    if (released !== undefined) {
      // Hidden again, under its old placeholder.
      const { released: _, only: __, ...hidden } = released;
      const otherwise = only === "written" && trimmed !== released.value;
      const entry: VaultEntry = {
        ...hidden,
        ...(owner === undefined ? {} : { owner }),
        ...(only === undefined ? {} : { only: otherwise ? "here" : only }),
      };
      this.insert(entry);
      this.unsaved.push(entry);
      if (otherwise) return this.hideWritten(entry, trimmed, kind);
      return this.placeholderAsWritten(entry, trimmed, true, kind);
    }
    let existing = this.byKey.get(vaultKey(trimmed));
    if (existing !== undefined) {
      // Not the value's own spelling: "Bo" is the player, "bo" stays a word outside `/home/bo`.
      if (
        only === "written" &&
        owner === undefined &&
        existing.only !== undefined &&
        trimmed !== existing.value
      )
        return this.hideWritten(existing, trimmed, kind);
      const owned = owner !== undefined && existing.owner === undefined;
      const wider = existing.only !== undefined && only !== "here" && existing.only !== only;
      if (owned || wider) {
        const { only: _, ...rest } = existing;
        existing = {
          ...rest,
          ...(owned ? { owner } : {}),
          ...(only === undefined ? {} : { only }),
        };
        this.insert(existing);
        this.unsaved.push(existing);
      }
      return this.placeholderAsWritten(existing, trimmed, true, kind);
    }
    const entry: VaultEntry = {
      value: trimmed,
      kind,
      placeholder: this.nextPlaceholder(kind),
      ...(owner === undefined ? {} : { owner }),
      ...(only === undefined ? {} : { only }),
    };
    this.insert(entry);
    this.unsaved.push(entry);
    return entry.placeholder;
  }

  /**
   * Protects a value under a placeholder that says what it is, such as `⟦PLACE:home⟧` for the
   * address of someone's home, for `owner` alone. A name another value has gets `-2`, `-3`, … A
   * forgotten placeholder of the same owner is given out again: the name stands for what it names
   * now, as when someone moves house. A value the vault hides already keeps its placeholder, and
   * stays with the player who owns it.
   */
  protectNamed(value: string, kind: string, name: string, owner?: string): string {
    const trimmed = value.trim();
    if (trimmed.length < 2)
      throw new Error("Refusing to protect a value shorter than two characters");
    if (!/^[A-Z]+$/.test(kind))
      throw new Error(`Placeholder kind must be upper-case letters, got "${kind}"`);
    if (!PLACEHOLDER_NAME.test(name) || name.length > MAX_NAME_LENGTH)
      throw new Error(
        `A placeholder's name must be lower-case letters, digits and dashes, got "${name}"`,
      );
    const key = vaultKey(trimmed);
    if (this.byKey.has(key) || this.releasedByKey.has(key))
      return this.protect(trimmed, kind, owner);
    for (let n = 1; ; n++) {
      const placeholder = `⟦${kind}:${n === 1 ? name : `${name}-${n}`}⟧`;
      const taken = this.byPlaceholder.get(placeholder);
      if (taken !== undefined && !(taken.forgotten && taken.owner === owner)) continue;
      const entry: VaultEntry = {
        value: trimmed,
        kind,
        placeholder,
        ...(owner === undefined ? {} : { owner }),
      };
      this.insert(entry);
      this.unsaved.push(entry);
      return placeholder;
    }
  }

  /**
   * Drops a value for good: from now on everyone, the model and tools only ever see its
   * placeholder. Only a hash of it is kept, so where it is written out again it is still hidden
   * behind that placeholder, with its owner. False when the vault doesn't hold it.
   */
  forget(placeholder: string): boolean {
    const entry = this.valueOf(placeholder);
    if (entry === undefined || entry.forgotten) return false;
    const only = entry.only === "here" && this.hasWritten(entry) ? "written" : entry.only;
    const tombstone: VaultEntry = {
      value: "",
      kind: entry.kind,
      placeholder: entry.placeholder,
      ...(entry.owner === undefined ? {} : { owner: entry.owner }),
      forgotten: true,
      hash: hashOf(entry.value),
      words: vaultKey(entry.value).split(" ").length,
      ...(only === undefined ? {} : { only }),
    };
    this.byKey.delete(vaultKey(entry.value));
    this.insert(tombstone);
    this.unsaved.push(tombstone);
    // Its spellings go with it, so none of them stays stored.
    for (const spelling of this.entries) {
      if (spelling.spellingOf !== entry.placeholder || spelling.forgotten) continue;
      const gone: VaultEntry = {
        value: "",
        kind: spelling.kind,
        placeholder: spelling.placeholder,
        spellingOf: entry.placeholder,
        forgotten: true,
      };
      this.insert(gone);
      this.unsaved.push(gone);
    }
    return true;
  }

  /**
   * Makes a value readable again: text no longer has it replaced, and its placeholder is put back
   * wherever it is still stored, the model's requests included. Owned and forgotten values can't
   * be released. False when there is nothing to release.
   */
  release(placeholder: string): boolean {
    const entry = this.valueOf(placeholder);
    if (entry === undefined || entry.forgotten || entry.released || entry.owner !== undefined)
      return false;
    const released: VaultEntry = { ...entry, released: true };
    this.insert(released);
    this.unsaved.push(released);
    return true;
  }

  /** Whether the vault hides `value` already. */
  knows(value: string): boolean {
    return this.byKey.has(vaultKey(value));
  }

  /** Whether `value` was forgotten: it stays hidden behind its old placeholder. */
  forgot(value: string): boolean {
    return this.forgottenByHash.has(hashOf(value));
  }

  /** The placeholder `value` is hidden under; undefined when it isn't hidden. */
  placeholderOf(value: string): string | undefined {
    return this.byKey.get(vaultKey(value))?.placeholder;
  }

  /**
   * The entry behind a placeholder, forgotten ones included. A spelling comes with the owner and
   * state of the value it spells.
   */
  get(placeholder: string): VaultEntry | undefined {
    const entry = this.byPlaceholder.get(placeholder);
    if (entry?.spellingOf === undefined) return entry;
    const value = this.valueOf(placeholder);
    if (value === undefined || value === entry) return entry;
    return {
      ...value,
      value: value.forgotten ? "" : entry.value,
      placeholder: entry.placeholder,
      spellingOf: entry.spellingOf,
    };
  }

  /**
   * Replaces personal values with placeholders: first registers what the detectors find, then
   * replaces every known value. Deterministic for a given vault, and idempotent: placeholders in
   * the input are left as they are. Values found for the first time get `owner`, if given.
   */
  redact(text: string, detectors: readonly PiiDetector[], owner?: string): string {
    if (text === "") return text;
    const cache = this.cacheFor(detectors);
    const cached = cache.texts.get(text);
    if (cached !== undefined) return cached;
    const before = this.changes;
    const redacted = mapOutsidePlaceholders(this.withReleased(text), (outer) =>
      mapOutsidePlaceholders(this.hideForgotten(outer, detectors), (segment) => {
        let found = "";
        let last = 0;
        const spans = pickSpans(segment, detectors);
        const known = spans.some(({ onlyHere }) => onlyHere) ? this.knownIn(segment) : [];
        for (const span of spans) {
          const value = segment.slice(span.start, span.end);
          if (this.forgot(value)) continue;
          // Part of a longer known value, such as the postcode in someone's home address: that
          // value is hidden whole, with its owner, so it must not be taken apart here.
          if (
            span.onlyHere &&
            known.some(
              ({ start, end }) =>
                start <= span.start && end >= span.end && end - start > span.end - span.start,
            )
          )
            continue;
          // Only new values: an owner given here must not take a value others already saw.
          const of = this.byKey.has(vaultKey(value)) ? undefined : owner;
          // What someone owns is hidden everywhere.
          const only = span.onlyHere && of === undefined ? "here" : undefined;
          const placeholder = this.protect(value, span.kind, of, only);
          // A value found here only is replaced here; the rest wherever it is written.
          if (!span.onlyHere) continue;
          found += segment.slice(last, span.start) + placeholder;
          last = span.end;
        }
        return mapOutsidePlaceholders(found + segment.slice(last), (rest) =>
          this.replaceKnown(rest),
        );
      }),
    );
    // Values found here change the vault, and with it what other texts redact to.
    if (this.changes === before && cache.size + text.length <= MAX_CACHED_CHARS) {
      cache.texts.set(text, redacted);
      cache.size += text.length;
    }
    return redacted;
  }

  /**
   * `redact` for a request to the model: the spellings of a value become its own placeholder, so
   * "Ann" and "ann" are one person to the model, while what is stored keeps each spelling's
   * placeholder (and with it the text exactly as written). Spellings share their value's owner,
   * so who may see what is the same either way. With `seen`, notes where each spelling was, so
   * the model's answer can have it back (see `SpellingsSeen`); a placeholder it can't place stays
   * the value's own, which comes back as the value was first written.
   */
  redactForModel(text: string, detectors: readonly PiiDetector[], seen?: SpellingsSeen): string {
    if (text === "") return text;
    let cache = this.cacheFor(detectors);
    const cached = cache.forModel.get(text);
    if (cached !== undefined) {
      seen?.note(cache.texts.get(text) ?? "");
      return cached;
    }
    const redacted = this.redact(text, detectors);
    seen?.note(redacted);
    const merged =
      this.spellings.size === 0 || !redacted.includes("⟦")
        ? redacted
        : redacted.replace(PLACEHOLDER, (placeholder) => this.mainPlaceholder(placeholder));
    // Kept only when `redact` kept the text too: then the vault did not change in between.
    cache = this.cacheFor(detectors);
    if (cache.texts.get(text) === redacted) cache.forModel.set(text, merged);
    return merged;
  }

  /** The placeholder the model sees for `placeholder`: its value's own, for a spelling. */
  mainPlaceholder(placeholder: string): string {
    const entry = this.byPlaceholder.get(placeholder);
    if (entry?.spellingOf === undefined) return placeholder;
    // A user name stays apart from the name it spells, so a path or login the model writes with
    // it comes back as `vegard`, not "Vegard".
    return this.byPlaceholder.get(entry.spellingOf)?.kind === entry.kind
      ? entry.spellingOf
      : placeholder;
  }

  /** The redacted texts for `detectors` at this version of the vault, emptied when it changes. */
  private cacheFor(detectors: readonly PiiDetector[]): Redacted {
    if (this.redacted.version !== this.changes)
      this.redacted = { version: this.changes, byDetectors: new Map() };
    const { byDetectors } = this.redacted;
    let cache = byDetectors.get(detectors);
    if (cache === undefined) {
      // An assistant uses three sets: its own, and those for the web (`detectorsFor`).
      if (byDetectors.size >= 3) byDetectors.clear();
      cache = { size: 0, texts: new Map(), forModel: new Map() };
      byDetectors.set(detectors, cache);
    }
    return cache;
  }

  /** Puts the values back. Placeholders this vault does not know, or forgot, stay as they are. */
  rehydrate(text: string): string {
    if (!text.includes("⟦")) return text;
    return text.replace(PLACEHOLDER, (placeholder) => {
      const entry = this.get(placeholder);
      return entry === undefined || entry.forgotten ? placeholder : entry.value;
    });
  }

  /**
   * Puts back only the values `viewer` may see, as `showTo` decides: for what a player's turn or
   * decision acts on, such as a tool's arguments. Without a viewer, owned values stay placeholders.
   */
  rehydrateFor(viewer: string | undefined, text: string): string {
    if (!text.includes("⟦")) return text;
    return text.replace(PLACEHOLDER, (placeholder) =>
      this.visibleTo(viewer, placeholder)
        ? (this.byPlaceholder.get(placeholder)?.value ?? placeholder)
        : placeholder,
    );
  }

  /**
   * Text as `viewer` may see it: values someone else owns become their placeholders, also where
   * they are written out, and placeholders of values the viewer may see are put back. Without a
   * viewer, every owned value is hidden.
   */
  showTo(viewer: string | undefined, text: string): string {
    if (text === "") return text;
    const hidden = mapOutsidePlaceholders(text, (segment) => this.hideOwned(segment, viewer));
    if (!hidden.includes("⟦")) return hidden;
    return hidden.replace(PLACEHOLDER, (placeholder) => {
      const entry = this.get(placeholder);
      if (entry === undefined || entry.forgotten) return placeholder;
      return entry.owner === undefined || entry.owner === viewer ? entry.value : placeholder;
    });
  }

  /** Whether `viewer` may see what is behind a placeholder. */
  visibleTo(viewer: string | undefined, placeholder: string): boolean {
    const entry = this.get(placeholder);
    return (
      entry !== undefined &&
      !entry.forgotten &&
      (entry.owner === undefined || entry.owner === viewer)
    );
  }

  /**
   * Text with forgotten values written out replaced by their placeholders. The vault has only
   * their hashes, so it tries what the detectors find and each run of as many words as a
   * forgotten value has, with the punctuation around it and a possessive `s` taken off.
   */
  private hideForgotten(text: string, detectors: readonly PiiDetector[]): string {
    if (this.forgottenByHash.size === 0 || text === "") return text;
    const found: { start: number; end: number; placeholder: string }[] = [];
    for (const span of pickSpans(text, detectors)) {
      const entry = this.forgottenByHash.get(hashOf(text.slice(span.start, span.end)));
      if (entry !== undefined) found.push({ ...span, placeholder: entry.placeholder });
    }
    this.forgottenWords ??= [
      ...new Set([...this.forgottenByHash.values()].map((entry) => entry.words ?? 1)),
    ].sort((a, b) => b - a);
    const words = [...text.matchAll(/\S+/gu)].map((match) => ({
      start: match.index,
      end: match.index + match[0].length,
    }));
    for (const count of this.forgottenWords)
      for (let i = 0; i + count <= words.length; i++) {
        const match = this.forgottenAt(text, words[i]!.start, words[i + count - 1]!.end);
        if (match !== undefined) found.push(match);
      }
    if (found.length === 0) return text;
    found.sort((a, b) => a.start - b.start || b.end - a.end);
    let result = "";
    let last = 0;
    for (const match of found) {
      if (match.start < last) continue;
      result += text.slice(last, match.start) + match.placeholder;
      last = match.end;
    }
    return result + text.slice(last);
  }

  /** The forgotten value from `start` to `end`, with the punctuation around it or without. */
  private forgottenAt(
    text: string,
    start: number,
    end: number,
  ): { start: number; end: number; placeholder: string } | undefined {
    const run = text.slice(start, end);
    const lead = /^[("'«“‘<[{]+/u.exec(run)?.[0].length ?? 0;
    const trail = /[.,;:!?)"'»”’>\]}]+$/u.exec(run)?.[0].length ?? 0;
    for (const from of lead === 0 ? [start] : [start, start + lead])
      for (const to of trail === 0 ? [end] : [end, end - trail]) {
        if (to - from < 2) continue;
        const entry = this.forgottenByHash.get(hashOf(text.slice(from, to)));
        if (entry !== undefined && this.hiddenAs(entry, text.slice(from, to)))
          return { start: from, end: to, placeholder: entry.placeholder };
        // "Anns bil": names and places may take a possessive `s`.
        if (text[to - 1] !== "s" || to - 1 - from < 2) continue;
        const named = this.forgottenByHash.get(hashOf(text.slice(from, to - 1)));
        if (named !== undefined && named.only === undefined && POSSESSIVE_KINDS.has(named.kind))
          return { start: from, end: to - 1, placeholder: named.placeholder };
      }
    return undefined;
  }

  /** Whether a forgotten value is hidden outside what detectors find; only its hash is known. */
  private hiddenAs(entry: VaultEntry, written: string): boolean {
    return entry.only === undefined || (entry.only === "written" && /^\p{Lu}/u.test(written));
  }

  /** Text with the placeholders of released values put back. */
  private withReleased(text: string): string {
    if (this.releasedByKey.size === 0 || !text.includes("⟦")) return text;
    return text.replace(PLACEHOLDER, (placeholder) => {
      const entry = this.get(placeholder);
      return entry?.released ? entry.value : placeholder;
    });
  }

  private hideOwned(text: string, viewer: string | undefined): string {
    let matcher = this.hiddenFrom.get(viewer);
    if (matcher === undefined) {
      const entries = [...this.byKey.entries()].filter(
        ([, entry]) => entry.owner !== undefined && entry.owner !== viewer,
      );
      matcher = entries.length === 0 ? null : this.matcherFor(entries);
      this.hiddenFrom.set(viewer, matcher);
    }
    if (matcher === null) return text;
    return matcher.replace(text, (match) => {
      const entry = this.byKey.get(vaultKey(match));
      return entry === undefined ? match : this.placeholderAsWritten(entry, match, false);
    });
  }

  private replaceKnown(text: string): string {
    if (this.byKey.size === 0) return text;
    return this.knownMatcher().replace(text, (match) => {
      const entry = this.byKey.get(vaultKey(match));
      if (entry === undefined || !this.hidesWritten(entry, match)) return match;
      return this.placeholderAsWritten(entry, match, true);
    });
  }

  private knownMatcher(): KeyMatcher {
    this.matcher ??= this.matcherFor(
      [...this.byKey.entries()].filter(
        ([, entry]) => entry.only !== "here" || this.hasWritten(entry),
      ),
    );
    return this.matcher;
  }

  /** Where `replaceKnown` would replace a value in `text`. */
  private knownIn(text: string): Span[] {
    const spans: Span[] = [];
    if (this.byKey.size === 0) return spans;
    this.knownMatcher().replace(text, (match, start) => {
      const entry = this.byKey.get(vaultKey(match));
      if (entry !== undefined && this.hidesWritten(entry, match))
        spans.push({ start, end: start + match.length });
      return match;
    });
    return spans;
  }

  /** Whether `entry`'s value is hidden wherever it is `written` so. */
  private hidesWritten(entry: VaultEntry, written: string): boolean {
    if (entry.only === undefined) return true;
    if (entry.only === "written" && written === entry.value) return true;
    return this.spellings.get(entry.placeholder)?.get(written)?.only === "written";
  }

  private hasWritten(entry: VaultEntry): boolean {
    const spellings = this.spellings.get(entry.placeholder)?.values() ?? [];
    return [...spellings].some(({ only }) => only === "written");
  }

  /** Hides `written`, a spelling of `entry`'s value, only written exactly so. */
  private hideWritten(entry: VaultEntry, written: string, kind: string): string {
    const known = this.spellings.get(entry.placeholder)?.get(written);
    if (known?.only === "written") return known.placeholder;
    const spelling: VaultEntry = {
      ...(known ?? {
        value: written,
        kind,
        placeholder: this.nextPlaceholder(kind),
        spellingOf: entry.placeholder,
      }),
      only: "written",
    };
    this.insert(spelling);
    this.unsaved.push(spelling);
    return spelling.placeholder;
  }

  /** `matcherOf`, where a value takes a possessive `s` if any of its spellings does. */
  private matcherFor(entries: readonly (readonly [string, VaultEntry])[]): KeyMatcher {
    return matcherOf(entries, (entry) =>
      [entry, ...(this.spellings.get(entry.placeholder)?.values() ?? [])].some(({ kind }) =>
        POSSESSIVE_KINDS.has(kind),
      ),
    );
  }

  /** The value a placeholder stands for: its own entry, or the one it is a spelling of. */
  private valueOf(placeholder: string): VaultEntry | undefined {
    const entry = this.byPlaceholder.get(placeholder);
    if (entry?.spellingOf === undefined) return entry;
    return this.byPlaceholder.get(entry.spellingOf) ?? entry;
  }

  /**
   * The placeholder of `entry`'s value as `written`: the entry's own when written the same way,
   * else its spelling's, which `create` adds when there is none yet. A named placeholder
   * (⟦PLACE:home⟧) stays as it is, since its name is what the model needs. `found` is the kind a
   * detector or caller says it is; without one, a known spelling keeps its kind.
   */
  private placeholderAsWritten(
    entry: VaultEntry,
    written: string,
    create: boolean,
    found?: string,
  ): string {
    if (written === entry.value || entry.placeholder.includes(":")) return entry.placeholder;
    const known = this.spellings.get(entry.placeholder)?.get(written);
    // Found as a user name now, stored as a name before user names were told apart.
    const renamed = found === "USERNAME" && known !== undefined && known.kind !== found;
    if (known !== undefined && !renamed) return known.placeholder;
    if (!create) return entry.placeholder;
    const kind = found ?? entry.kind;
    const spelling: VaultEntry = {
      value: written,
      kind,
      placeholder: this.nextPlaceholder(kind),
      spellingOf: entry.placeholder,
      ...(known?.only === undefined ? {} : { only: known.only }),
    };
    this.insert(spelling);
    this.unsaved.push(spelling);
    return spelling.placeholder;
  }

  private nextPlaceholder(kind: string): string {
    return `⟦${kind}${(this.counters.get(kind) ?? 0) + 1}⟧`;
  }

  private insert(entry: VaultEntry): void {
    const match = /^⟦([A-Z]+)(\d+|:[a-z0-9-]{1,24})⟧$/.exec(entry.placeholder);
    if (match === null) throw new Error(`Malformed placeholder ${entry.placeholder}`);
    const [, kind = "", n = ""] = match;
    if (entry.spellingOf !== undefined) {
      // Text matches the value it spells, so the matchers stay as they are, unless the spelling
      // is of another kind, which may take a possessive, or is hidden more widely than the value.
      if (
        entry.only !== undefined ||
        this.byPlaceholder.get(entry.spellingOf)?.kind !== entry.kind
      ) {
        this.matcher = undefined;
        this.hiddenFrom.clear();
      }
      let spellings = this.spellings.get(entry.spellingOf);
      if (spellings === undefined) {
        spellings = new Map();
        this.spellings.set(entry.spellingOf, spellings);
      }
      const previous = this.byPlaceholder.get(entry.placeholder);
      if (previous !== undefined) spellings.delete(previous.value);
      if (!entry.forgotten) spellings.set(entry.value, entry);
      this.byPlaceholder.set(entry.placeholder, entry);
      if (!n.startsWith(":"))
        this.counters.set(kind, Math.max(this.counters.get(kind) ?? 0, Number(n)));
      this.changes++;
      return;
    }
    const key = vaultKey(entry.value);
    // An entry's last state wins: a released value is no longer hidden, and the reverse.
    const previous = this.byPlaceholder.get(entry.placeholder);
    if (previous !== undefined && !previous.forgotten) {
      this.byKey.delete(vaultKey(previous.value));
      this.releasedByKey.delete(vaultKey(previous.value));
    }
    if (previous?.hash !== undefined) this.forgottenByHash.delete(previous.hash);
    if (entry.released) this.releasedByKey.set(key, entry);
    else if (!entry.forgotten) this.byKey.set(key, entry);
    else if (entry.hash !== undefined) this.forgottenByHash.set(entry.hash, entry);
    this.byPlaceholder.set(entry.placeholder, entry);
    if (!n.startsWith(":"))
      this.counters.set(kind, Math.max(this.counters.get(kind) ?? 0, Number(n)));
    this.matcher = undefined;
    this.forgottenWords = undefined;
    this.hiddenFrom.clear();
    this.changes++;
  }
}

/**
 * Where the spellings of values were in one request to the model, so its answer gets them back:
 * the model only sees a value's own placeholder (`Vault.redactForModel`), and writes
 * `/home/⟦NAME1⟧` where the request had `/home/⟦NAME2⟧` for `/home/kari`. What tells them apart is
 * the text right before the placeholder, back to whitespace or another placeholder: where the
 * request had one spelling only after that same text, the answer gets that spelling's
 * placeholder. Everywhere else, such as after a space in prose, the value's own placeholder stays
 * and comes back as the value was first written. Only the text before counts, so a streamed answer
 * never changes what it has shown.
 */
export class SpellingsSeen {
  /** By main placeholder and the text before it: the placeholder there, null when it varied. */
  private readonly after = new Map<string, string | null>();

  constructor(private readonly vault: Pick<Vault, "mainPlaceholder">) {}

  /** Notes the placeholders of `stored`, a text as `Vault.redact` gives it. */
  note(stored: string): void {
    if (!stored.includes("⟦")) return;
    for (const match of stored.matchAll(PLACEHOLDER)) {
      const before = textBefore(stored, match.index);
      if (before === "") continue;
      const key = `${this.vault.mainPlaceholder(match[0])} ${before}`;
      const known = this.after.get(key);
      if (known === undefined) this.after.set(key, match[0]);
      else if (known !== match[0]) this.after.set(key, null);
    }
  }

  /** The model's `text` with each placeholder as the spelling the request had in its place. */
  restore(text: string): string {
    if (this.after.size === 0 || !text.includes("⟦")) return text;
    let result = "";
    let last = 0;
    for (const match of text.matchAll(PLACEHOLDER)) {
      const before = textBefore(text, match.index);
      const spelling = before === "" ? undefined : this.after.get(`${match[0]} ${before}`);
      result += text.slice(last, match.index) + (spelling ?? match[0]);
      last = match.index + match[0].length;
    }
    return result + text.slice(last);
  }
}

/** The text right before `index`, back to whitespace, a placeholder or the start. */
function textBefore(text: string, index: number): string {
  let start = index;
  while (start > 0 && !/\s/u.test(text[start - 1]!) && text[start - 1] !== "⟧") start--;
  return text.slice(start, index);
}

/** What a forgotten value is known by: the SHA-256 of its key. */
function hashOf(value: string): string {
  return createHash("sha256").update(vaultKey(value)).digest("hex");
}

/**
 * What matches the keys, as one alternation of them would, longest first, so "Ann Berg" wins over
 * "Ann". Each key carries its own word boundaries, so where "Ann Berg" fails ("Ann Bergen") the
 * matcher falls back to "Ann". Whitespace in a key matches any run of whitespace; names and places
 * may take a possessive `s`. A trie of the keys finds them, not the alternation itself, which at
 * 10k values took seconds per request (see `KeyMatcher`).
 */
function matcherOf(
  entries: readonly (readonly [string, VaultEntry])[],
  possessive: (entry: VaultEntry) => boolean,
): KeyMatcher {
  return new KeyMatcher(
    [...entries]
      .sort(([a], [b]) => b.length - a.length)
      .map(([key, entry]) => {
        const body = key
          .split(" ")
          .map((part) => part.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"))
          .join("\\s+");
        const before = WORD.test(key[0] ?? "") ? "(?<![\\p{L}\\p{N}_])" : "";
        const after = !WORD.test(key.at(-1) ?? "")
          ? ""
          : possessive(entry)
            ? "(?=s?(?![\\p{L}\\p{N}_]))"
            : "(?![\\p{L}\\p{N}_])";
        return { key, source: before + body + after };
      }),
  );
}

/** Applies `change` to the text between placeholders, leaving the placeholders untouched. */
function mapOutsidePlaceholders(text: string, change: (segment: string) => string): string {
  let result = "";
  let last = 0;
  for (const match of text.matchAll(PLACEHOLDER)) {
    result += change(text.slice(last, match.index)) + match[0];
    last = match.index + match[0].length;
  }
  return result + change(text.slice(last));
}

type Found = Span & { readonly kind: string; readonly onlyHere: boolean };

/** Detector spans without overlaps: earlier first, then longer, then the earlier detector. */
function pickSpans(text: string, detectors: readonly PiiDetector[]): Found[] {
  const spans: (Found & { rank: number })[] = [];
  detectors.forEach((detector, rank) => {
    for (const span of detector.find(text)) {
      if (span.end - span.start < 2) continue;
      const onlyHere = detector.onlyHere?.(text.slice(span.start, span.end)) ?? false;
      spans.push({ ...span, kind: detector.kind, onlyHere, rank });
    }
  });
  spans.sort((a, b) => a.start - b.start || b.end - b.start - (a.end - a.start) || a.rank - b.rank);
  const picked: Found[] = [];
  let end = 0;
  for (const span of spans) {
    if (span.start < end) continue;
    picked.push(span);
    end = span.end;
  }
  return picked;
}

/**
 * Drops an unfinished placeholder from the end of streamed text, so `⟦NA` never shows before
 * `ME1⟧` arrives and the value can be put back.
 */
export function withoutPartialPlaceholder(text: string): string {
  const open = text.lastIndexOf("⟦");
  if (open === -1 || text.indexOf("⟧", open) !== -1) return text;
  if (text.length - open > MAX_PLACEHOLDER_LENGTH) return text;
  return /^⟦[A-Z]*(?:\d*|:[a-z0-9-]*)$/.test(text.slice(open)) ? text.slice(0, open) : text;
}
