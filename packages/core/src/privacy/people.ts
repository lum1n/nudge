import type { PiiDetector, Span } from "./detectors.ts";
import { AMBIGUOUS, CUES, FIRST_NAMES, LAST_NAMES } from "./name-lists.ts";
import { GIVEN_NAMES } from "./lists/given-names.ts";
import { isNorwegianPlace } from "./places.ts";
import { isPublicName } from "./public-names.ts";

/** A capitalized word: a letter in upper case, then letters, with hyphenated parts. */
const WORD = /\p{Lu}[\p{Ll}\p{Lu}'’]*(?:-\p{Lu}?[\p{Ll}'’]+)*/u;

/**
 * Given names that still count typed in lower case, as people do in a chat ("hent emma kl 4"):
 * those that are no word in Norwegian or English. Short ones are too easily something else.
 */
const LOWER_NAMES = new Set(
  GIVEN_NAMES.filter((name) => name.length >= 4 && !AMBIGUOUS.has(name)).map((name) =>
    name.toLowerCase(),
  ),
);
/** A word in lower case on its own, not part of a path, a host or an identifier. */
const LOWER_WORD =
  /(?<![\p{L}\p{N}_./:@#$-])\p{Ll}{4,}(?![\p{L}\p{N}_/:@(=-]|\.[\p{L}\p{N}]| *=)/gu;

/**
 * Finds people's names: capitalized words that are known given names, with the capitalized words
 * right after them as family names; known family names after a capitalized word; whole names from
 * `extra`; a capitalized word after a greeting, sign-off or title; and given names in lower case
 * that are no other word. Famous people's names stay.
 */
export function nameDetector(extra: readonly string[] = []): PiiDetector {
  const first = new Set([...FIRST_NAMES, ...GIVEN_NAMES]);
  const last = new Set(LAST_NAMES);
  const whole: string[] = [];
  for (const name of extra) {
    const clean = name.trim();
    if (clean === "") continue;
    if (/\s/.test(clean)) whole.push(clean);
    else first.add(clean);
  }
  const cue = new RegExp(
    // Only the cue words ignore case; the name after them must be capitalized.
    `(?:^|[^\\p{L}])(?i:${CUES.map((c) => c.replace(/[.*+?^${}()|[\]\\]/g, "\\$&").replace(/ /g, "\\s+")).join("|")})[,:]?\\s+(${WORD.source}(?:[ \\t]+${WORD.source}){0,2})`,
    "gu",
  );
  const words = new RegExp(WORD.source, "gu");
  /** The given name a word is, without a possessive: "Theos", "Emma's". */
  const givenName = (word: string): string | undefined => {
    if (first.has(word) || first.has(word.split("-")[0]!)) return word;
    const name = word.replace(/['’]?s$/u, "");
    // Not "This" for Thi, nor "Philips" for Philip.
    if (name === word || (name.length < 4 && !/['’]/u.test(word))) return undefined;
    return first.has(name) && !isEverydayName(name) && !isPublicName(word) ? name : undefined;
  };
  return {
    kind: "NAME",
    *find(text) {
      const spans: Span[] = [];
      for (const name of whole) {
        const pattern = new RegExp(
          `(?<![\\p{L}\\p{N}])${name.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}(?![\\p{L}\\p{N}])`,
          "gu",
        );
        for (const match of text.matchAll(pattern))
          spans.push({ start: match.index, end: match.index + match[0].length });
      }
      for (const match of text.matchAll(cue)) {
        const name = match[1]!;
        const start = match.index + match[0].length - name.length;
        spans.push({ start, end: start + name.length });
      }
      // Any name written beside an e-mail address of its own: "Zubair Khan <zubair.khan@…>".
      for (const match of text.matchAll(BESIDE_MAIL)) {
        const [name, first] = [match.groups!.name!, match.groups!.first!];
        if (plain(match.groups!.user!).startsWith(plain(first)))
          spans.push({ start: match.index, end: match.index + name.length });
      }
      const tokens = [...text.matchAll(words)].map((m) => ({
        text: m[0],
        start: m.index,
        end: m.index + m[0].length,
      }));
      for (let i = 0; i < tokens.length; i++) {
        const token = tokens[i]!;
        // The words that follow it in a run, separated by single spaces only.
        let end = i;
        while (
          end + 1 < tokens.length &&
          text.slice(tokens[end]!.end, tokens[end + 1]!.start) === " " &&
          end - i < 2
        )
          end++;
        const given = givenName(token.text);
        const next = tokens[i + 1];
        const hasFamily = end > i && next !== undefined;
        if (given !== undefined) {
          // "Per dag" at a sentence's start is the word; "spør Per" mid-sentence is the name.
          const before = text.slice(Math.max(0, token.start - 3), token.start);
          if (AMBIGUOUS.has(token.text) && !hasFamily && !/\p{Ll} $/u.test(before)) continue;
          spans.push({
            start: token.start,
            end: hasFamily ? tokens[end]!.end : token.start + given.length,
          });
          i = hasFamily ? end : i;
          continue;
        }
        // A known family name after a capitalized word that isn't a sentence's first: "Ivar Aasen".
        if (next !== undefined && end > i && last.has(next.text)) {
          const startsSentence = /(^|[.!?:]\s*|\n\s*)$/.test(text.slice(0, token.start));
          if (!startsSentence) {
            spans.push({ start: token.start, end: next.end });
            i++;
          }
        }
      }
      for (const match of text.matchAll(LOWER_WORD))
        if (LOWER_NAMES.has(match[0]))
          spans.push({ start: match.index, end: match.index + match[0].length });
      // "Erling Haaland" and "Jonas Gahr Støre" are known to everyone.
      for (const { start, end: whole } of merge(spans)) {
        // Without the possessive, "Kari Solheim's" is the same person as "Kari Solheim".
        const end = whole - possessive(text.slice(start, whole), last);
        if (
          // "Finn.no" is a site.
          !/^\.[a-z]{2,}/u.test(text.slice(end, end + 6)) &&
          !isPublicName(text.slice(start, whole)) &&
          !isPublicName(text.slice(start, end)) &&
          !STREET_AFTER.test(text.slice(end, end + 16))
        )
          yield { start, end };
      }
    },
  };
}

const BESIDE_MAIL =
  /(?<!\p{L})(?<name>(?<first>\p{Lu}[\p{L}'’-]{2,})(?: \p{Lu}[\p{L}'’-]+){1,3})(?: ?\([^()\n]{1,30}\))?["']?[,:]? ?[<(]?(?<user>[\w.+-]+)@/gu;

/** Without accents and case, as names are written in e-mail addresses. */
const plain = (name: string) => name.toLowerCase().normalize("NFD").replace(/\p{M}/gu, "");

/** Endings of family names, after which an "s" is a Norwegian possessive: "Kari Solheims bil". */
const FAMILY_ENDING = /(?:sen|son|heim|berg|land|lund|dal|rud|haug|vold|stad|vik|eng|seth?)s$/u;

/** How many letters at the end of a name are a possessive: "Emma's", "Kari Solheims". */
function possessive(name: string, last: ReadonlySet<string>): number {
  const mark = /['’]s?$/u.exec(name);
  if (mark !== null) return mark[0].length;
  const word = /\s(\S+)s$/u.exec(name)?.[1];
  if (word === undefined || last.has(`${word}s`)) return 0;
  return last.has(word) || FAMILY_ENDING.test(`${word}s`) ? 1 : 0;
}

const STREET =
  "(?:gata|gaten|gate|veien|vegen|vei|veg|plassen|plass|allé|alle|stien|sti|bakken|svingen|terrassen|terrasse|torget|tunet|lia|haugen|kroken)";

/** After a name that is a street's: "Karl Johans gate". An address with a number is hidden whole. */
const STREET_AFTER =
  /^s? (?:gate|gata|gaten|vei|veien|veg|vegen|plass|plassen|allé|street|road|avenue)(?!\p{L})/iu;

/**
 * Norwegian street addresses: `Storgata 5B`, `Kirkeveien 12`. The town after one stays readable, as
 * places do, and its postcode is `postcodeDetector`'s, so an address has the same placeholder with
 * and without them.
 */
export const addressDetector: PiiDetector = (() => {
  const number = String.raw`\d{1,4}(?: ?[A-Z]|[a-z])?(?![\p{L}\p{N}])`;
  const start = String.raw`(?<![\p{L}\p{N}])`;
  const old = "(?:(?:Gamle|Nedre|Øvre|Store|Lille|Nordre|Søndre|Vestre|Østre) )?";
  const patterns = [
    String.raw`${start}${old}\p{Lu}[\p{L}.-]*${STREET}\s+${number}(?:,?\s+(?:H|U|K)\d{4}(?!\d))?`,
    // Two words ("Kong Oscars gate 4", "Jens Bjelkes gate 12").
    String.raw`${start}\p{Lu}[\p{L}.-]*\s+\p{Lu}?[\p{L}.-]*s?\s+${STREET}\s+${number}`,
    // "14 Harcourt Street", "42 Maple Avenue".
    String.raw`${start}\d{1,5}[A-Z]?(?: \p{Lu}[\p{L}'’-]+){1,3} (?:Street|Road|Avenue|Lane|Drive|Court|Crescent|Terrace|Boulevard)(?!\p{L})`,
  ].map((source) => new RegExp(source, "gu"));
  // Any name, when a postcode and its town follow: "Granåsen 22, 2080 Eidsvoll".
  const beforeTown = new RegExp(
    String.raw`${start}(?<name>\p{Lu}[\p{L}.-]*(?: \p{Lu}[\p{L}.-]*)?) ${number}(?=,?\s+\d{4}\s+(?<town>\p{Lu}[\p{L}-]+))`,
    "gu",
  );
  return {
    kind: "ADDRESS",
    *find(text) {
      const spans: Span[] = [];
      for (const pattern of patterns)
        for (const match of text.matchAll(pattern))
          spans.push({ start: match.index, end: match.index + match[0].length });
      for (const match of text.matchAll(beforeTown)) {
        // "Dec 24, 2026 Oslo" is a date.
        if (NOT_STREET.test(match.groups!.name!) || !isNorwegianPlace(match.groups!.town!))
          continue;
        spans.push({ start: match.index, end: match.index + match[0].length });
      }
      yield* merge(spans);
    },
  };
})();

/** What a number and a year may follow: months, weeks and the like. */
const NOT_STREET =
  /(?:^| )(?:jan(?:uary|uar)?|feb(?:ruary|ruar)?|mar(?:ch|s)?|apr(?:il)?|may|mai|june?|juni|july?|juli|aug(?:ust)?|sept?(?:ember)?|o[ck]t(?:ober)?|nov(?:ember)?|de[cs](?:ember)?|uke|week|rom|room|side|page|kl|nr|no|linje|line|buss?|gate)\.?$/iu;

/** The postcode in `Storgata 5B, 0151 Oslo`. */
export const postcodeDetector: PiiDetector = {
  kind: "POSTCODE",
  *find(text) {
    for (const { end } of addressDetector.find(text)) {
      const after = /^,?\s+(\d{4})(?=\s+\p{Lu}\p{L})/u.exec(text.slice(end, end + 40));
      if (after !== null) yield { start: end + after[0].length - 4, end: end + after[0].length };
    }
  },
};

/** Overlapping spans as one, in order. */
function merge(spans: Span[]): Span[] {
  const sorted = [...spans].sort((a, b) => a.start - b.start || b.end - a.end);
  const out: Span[] = [];
  for (const span of sorted) {
    const last = out.at(-1);
    if (last !== undefined && span.start < last.end)
      out[out.length - 1] = { start: last.start, end: Math.max(last.end, span.end) };
    else out.push(span);
  }
  return out;
}

/** Parts of names that are too common as words to hide on their own. */
const COMMON_PARTS = new Set(["van", "von", "der", "den", "del", "les", "may", "will", "mark"]);

const EVERYDAY = new Set([...[...AMBIGUOUS].map((name) => name.toLowerCase()), ...COMMON_PARTS]);

/**
 * Whether a name is one word that is also an everyday word or a place ("Per", "Even", "Mark"), so
 * hiding it wherever it is written would hide words that are no one's name.
 */
export function isEverydayName(name: string): boolean {
  const word = name.trim().toLowerCase();
  return !/\s/u.test(word) && (EVERYDAY.has(word) || isNorwegianPlace(word));
}

const KNOWN = new Set(
  [...FIRST_NAMES, ...GIVEN_NAMES, ...LAST_NAMES].map((name) => name.toLowerCase()),
);

/**
 * Whether a player's name, or a part of it, is hidden however it is written: a whole name of two
 * words, or a known given or family name. Any other word ("Bo", "Planner") only as written.
 */
export function hiddenInAnyCase(name: string): boolean {
  return /\s/u.test(name) || (KNOWN.has(name.toLowerCase()) && !isEverydayName(name));
}

/** Players that are agents or assistants, as the a2a and peers extensions name them: no person. */
export function isAgentName(displayName: string): boolean {
  return /\((?:agent|assistant)\)$/u.test(displayName.trim());
}

/**
 * What to protect for a person's name: the whole name, and each given or family name of three
 * letters or more, so "Vegard" alone and "/home/vegard" are hidden too. Parts that are also
 * everyday words ("Per", "Even") are left to the whole name.
 */
export function nameParts(name: string): string[] {
  const whole = name.trim().replace(/\s+/gu, " ");
  if (whole.length < 2) return [];
  const parts = whole
    .split(/[\s-]+/u)
    .map((part) => part.replace(/^[^\p{L}]+|[^\p{L}]+$/gu, ""))
    .filter((part) => part.length >= 3 && !EVERYDAY.has(part.toLowerCase()));
  return [...new Set([whole, ...parts])];
}
