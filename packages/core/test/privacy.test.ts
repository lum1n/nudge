import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { BACKGROUND_CONTEXT } from "@earendil-works/chord/context";
import { type Context as ModelContext, Type } from "@earendil-works/pi-ai";
import { createModels } from "@earendil-works/pi-ai/models";
import {
  fauxAssistantMessage,
  fauxProvider,
  fauxText,
  fauxThinking,
  fauxToolCall,
} from "@earendil-works/pi-ai/providers/faux";
import { AssistantEntry, defineExtension, defineTool } from "@earendil-works/pi-durable";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import {
  builtinDetectors,
  createNudge,
  inTurn,
  LOBBY,
  type NudgeOptions,
  quasiIdentifierDetectors,
  Vault,
} from "../src/index.ts";
import { openRawDatabase } from "../src/encrypted-storage.ts";
import { MemoryDoc } from "../src/memory/memory.ts";
import { VaultDoc } from "../src/privacy/vault-doc.ts";
import { redactHistory, redactWhenOutdated } from "../src/privacy/redact-history.ts";
import { SpellingsSeen, withoutPartialPlaceholder } from "../src/privacy/vault.ts";

const context = BACKGROUND_CONTEXT;

const EMAIL = "kari.nordmann@example.no";
const IBAN = "NO93 8601 1117 947";
const PHONE = "+47 912 34 567";
const CARD = "4111 1111 1111 1111";
const FNR = "15059012387"; // valid control digits
const SECRETS = [EMAIL, IBAN, PHONE, CARD, FNR, "Kari"];

describe("Vault", () => {
  it("finds the built-in kinds and gives each value one stable placeholder", () => {
    const vault = new Vault();
    const text = `Mail ${EMAIL}, IBAN ${IBAN}, call ${PHONE}, card ${CARD}, fnr ${FNR}.`;
    const redacted = vault.redact(text, builtinDetectors);
    expect(redacted).toBe(
      "Mail ⟦EMAIL1⟧, IBAN ⟦IBAN1⟧, call ⟦PHONE1⟧, card ⟦CARD1⟧, fnr ⟦NATIONALID1⟧.",
    );
    // Written another way, it gets a placeholder of its own, for good, and comes back as written.
    const upper = `again ${EMAIL.toUpperCase()}`;
    expect(vault.redact(upper, builtinDetectors)).toBe("again ⟦EMAIL2⟧");
    expect(vault.redact(upper, builtinDetectors)).toBe("again ⟦EMAIL2⟧");
    expect(vault.rehydrate("again ⟦EMAIL2⟧")).toBe(upper);
    expect(vault.redact(redacted, builtinDetectors)).toBe(redacted);
    expect(vault.rehydrate(redacted)).toBe(text);
  });

  it("gives a value back exactly as it was written", () => {
    const vault = new Vault();
    vault.protect("Vegard", "NAME");
    for (const text of ["/home/vegard/x", "Vegard", "VEGARD", "Hi Vegard, see /home/vegard/x"]) {
      const redacted = vault.redact(text, builtinDetectors);
      expect(redacted).not.toMatch(/vegard/i);
      expect(vault.rehydrate(redacted)).toBe(text);
      expect(vault.rehydrateFor(undefined, redacted)).toBe(text);
    }
    expect(vault.redact("Vegard VEGARD vegard", [])).toBe("⟦NAME1⟧ ⟦NAME2⟧ ⟦USERNAME1⟧");
    // Saved and opened again, the spellings keep their placeholders.
    const reopened = new Vault(vault.entries);
    expect(reopened.rehydrate("⟦NAME1⟧ ⟦NAME2⟧ ⟦USERNAME1⟧")).toBe("Vegard VEGARD vegard");
    expect(reopened.redact("vegard", [])).toBe("⟦USERNAME1⟧");
    expect(reopened.protect("Vegard", "NAME")).toBe("⟦NAME1⟧");
    expect(reopened.protect("vegard", "NAME")).toBe("⟦USERNAME1⟧");
  });

  it("hides a value that is everyday text elsewhere only where it is found", () => {
    const vault = new Vault();
    const text = "Kari er født 3. mai 1958. Huset er fra 1958. cd /home/dev, then run dev";
    const redacted = vault.redact(text, builtinDetectors);
    expect(redacted).toBe(
      "⟦NAME1⟧ er født 3. mai ⟦BIRTHYEAR1⟧. Huset er fra 1958. cd /home/⟦USERNAME1⟧, then run dev",
    );
    expect(vault.redact(redacted, builtinDetectors)).toBe(redacted);
    expect(vault.rehydrate(redacted)).toBe(text);
    // Saved and opened again it is the same, and so once forgotten.
    const reopened = new Vault(vault.entries);
    expect(reopened.redact(text, builtinDetectors)).toBe(redacted);
    reopened.forget("⟦BIRTHYEAR1⟧");
    expect(reopened.redact("født 3. mai 1958, hus fra 1958", builtinDetectors)).toBe(
      "født 3. mai ⟦BIRTHYEAR1⟧, hus fra 1958",
    );
    // Hidden on purpose, it is hidden everywhere.
    vault.protect("dev", "PRIVATE", "p1");
    expect(vault.redact("run dev", [])).toBe("run ⟦USERNAME1⟧");
  });

  it("keeps a known value whole where a part of it is hidden only where found", () => {
    const vault = new Vault();
    vault.protectNamed("Storgata 5B, 0151 Oslo", "PLACE", "home", "ann");
    vault.protect("Per Hansen, født 3. mai 1958", "PRIVATE", "ann");
    const text = "Storgata 5B, 0151 Oslo. Per Hansen, født 3. mai 1958. Kirkeveien 12, 0368 Oslo";
    const redacted = vault.redact(text, builtinDetectors);
    expect(redacted).toBe("⟦PLACE:home⟧. ⟦PRIVATE1⟧. ⟦ADDRESS2⟧, ⟦POSTCODE1⟧ Oslo");
    // So it stays its owner's alone.
    expect(vault.showTo("bo", redacted)).toBe("⟦PLACE:home⟧. ⟦PRIVATE1⟧. Kirkeveien 12, 0368 Oslo");
    expect(vault.showTo("ann", redacted)).toBe(text);
  });

  it("hides a player's name as written after a user name or released value like it", () => {
    const found = new Vault();
    expect(found.redact("ls /home/bo", builtinDetectors)).toBe("ls /home/⟦USERNAME1⟧");
    const released = new Vault([
      { value: "bo", kind: "USERNAME", placeholder: "⟦USERNAME1⟧", released: true },
    ]);
    for (const vault of [found, released]) {
      vault.protect("Bo", "NAME", undefined, "written");
      const text = "Bo vil bo her. Bos bil. ls /home/bo";
      const redacted = "⟦NAME1⟧ vil bo her. ⟦NAME1⟧s bil. ls /home/⟦USERNAME1⟧";
      expect(vault.redact(text, builtinDetectors)).toBe(redacted);
      expect(vault.rehydrate(redacted)).toBe(text);
      const reopened = new Vault(vault.entries);
      expect(reopened.redact(text, builtinDetectors)).toBe(redacted);
      // Protected again at every open, which changes nothing.
      reopened.protect("Bo", "NAME", undefined, "written");
      expect(reopened.takeUnsaved()).toEqual([]);
      // Found as a user name written the same way, the name stays hidden elsewhere.
      reopened.redact("ls /home/Bo", builtinDetectors);
      expect(reopened.redact("Bo vil bo her", [])).toBe("⟦USERNAME2⟧ vil bo her");
      reopened.forget("⟦NAME1⟧");
      expect(reopened.redact("Bo vil bo her", [])).toBe("⟦USERNAME1⟧ vil bo her");
    }
  });

  it("hides a name's possessive when its user name was found first", () => {
    const vault = new Vault();
    vault.redact("ls /home/vegard", builtinDetectors);
    vault.protect("Vegard", "NAME");
    expect(vault.redact("Vegards bil", [])).toBe("⟦NAME1⟧s bil");
  });

  it("hides everywhere what someone's private message revealed", () => {
    const vault = new Vault();
    vault.redact("født 3. mai 1958", builtinDetectors, "p1");
    expect(vault.showTo("p2", "fra 1958")).toBe("fra ⟦BIRTHYEAR1⟧");
  });

  it("leaves no spelling of a forgotten value stored, one kept under two kinds included", () => {
    // As stored before user names had a kind of their own.
    const vault = new Vault([
      { value: "Vegard", kind: "NAME", placeholder: "⟦NAME1⟧" },
      { value: "vegard", kind: "NAME", placeholder: "⟦NAME2⟧", spellingOf: "⟦NAME1⟧" },
    ]);
    expect(vault.redact("/home/vegard", builtinDetectors)).toBe("/home/⟦USERNAME1⟧");
    expect(vault.rehydrate("⟦NAME2⟧")).toBe("vegard");
    vault.forget("⟦NAME1⟧");
    expect(JSON.stringify(vault.entries)).not.toMatch(/vegard/i);
  });

  it("gives a spelling its value's owner, and forgets the spellings with it", () => {
    const vault = new Vault();
    vault.protect("Vegard", "NAME", "p1");
    const redacted = vault.redact("cd /home/vegard", []);
    expect(redacted).toBe("cd /home/⟦NAME2⟧");
    expect(vault.get("⟦NAME2⟧")).toMatchObject({ value: "vegard", owner: "p1" });
    expect(vault.rehydrateFor("p1", redacted)).toBe("cd /home/vegard");
    expect(vault.rehydrateFor("p2", redacted)).toBe(redacted);
    expect(vault.showTo("p1", redacted)).toBe("cd /home/vegard");
    expect(vault.showTo("p2", "cd /home/vegard and Vegard")).toBe("cd /home/⟦NAME2⟧ and ⟦NAME1⟧");

    vault.takeUnsaved();
    expect(vault.forget("⟦NAME2⟧")).toBe(true);
    expect(vault.get("⟦NAME1⟧")?.forgotten).toBe(true);
    expect(vault.rehydrate(redacted)).toBe(redacted);
    const saved = vault.takeUnsaved();
    expect(saved.map((entry) => [entry.placeholder, entry.value, entry.forgotten])).toEqual([
      ["⟦NAME1⟧", "", true],
      ["⟦NAME2⟧", "", true],
    ]);
    // A forgotten value is still kept from the model, under its first placeholder.
    expect(vault.redact("vegard", [])).toBe("⟦NAME1⟧");
  });

  it("shows the model a value's spellings as one placeholder", () => {
    const vault = new Vault();
    vault.protect("Ann Berg", "NAME", "p1");
    const text = "Ann Berg, ann berg and ANN  BERG";
    // Stored, each spelling keeps a placeholder of its own.
    const stored = vault.redact(text, []);
    expect(stored).toBe("⟦NAME1⟧, ⟦NAME2⟧ and ⟦NAME3⟧");
    expect(vault.rehydrate(stored)).toBe(text);
    // The model sees one person, also in text stored with the spellings' placeholders.
    expect(vault.redactForModel(text, [])).toBe("⟦NAME1⟧, ⟦NAME1⟧ and ⟦NAME1⟧");
    expect(vault.redactForModel(stored, [])).toBe("⟦NAME1⟧, ⟦NAME1⟧ and ⟦NAME1⟧");
    // What it writes back comes back as first protected, for those allowed to see it.
    expect(vault.rehydrateFor("p1", "Hi ⟦NAME1⟧")).toBe("Hi Ann Berg");
    expect(vault.rehydrateFor("p2", "Hi ⟦NAME1⟧")).toBe("Hi ⟦NAME1⟧");
    expect(vault.showTo("p1", "Hi ⟦NAME1⟧")).toBe("Hi Ann Berg");
    expect(vault.showTo("p2", "Hi ⟦NAME1⟧")).toBe("Hi ⟦NAME1⟧");
    // A new spelling is stored before the model sees it, then merged too.
    vault.takeUnsaved();
    expect(vault.redactForModel("aNN bERG", [])).toBe("⟦NAME1⟧");
    expect(vault.takeUnsaved()).toMatchObject([{ value: "aNN bERG", spellingOf: "⟦NAME1⟧" }]);
    // Forgotten, the spellings stay one placeholder.
    vault.forget("⟦NAME1⟧");
    expect(vault.redactForModel(stored, [])).toBe("⟦NAME1⟧, ⟦NAME1⟧ and ⟦NAME1⟧");
  });

  it("gives the model's answer the spelling the request had after the same text", () => {
    const vault = new Vault();
    vault.protect("Kari", "NAME");
    const seen = new SpellingsSeen(vault);
    const sent = [
      "Kari keeps it in /home/kari/docs",
      "and ~kari/x, ~KARI/y, user=kari",
      "user=kari again",
    ].map((text) => vault.redactForModel(text, [], seen));
    expect(sent).toEqual([
      "⟦NAME1⟧ keeps it in /home/⟦NAME1⟧/docs",
      "and ~⟦NAME1⟧/x, ~⟦NAME1⟧/y, user=⟦NAME1⟧",
      "user=⟦NAME1⟧ again",
    ]);
    const answer = seen.restore("⟦NAME1⟧: /home/⟦NAME1⟧/docs, ~⟦NAME1⟧/z, user=⟦NAME1⟧ (⟦NAME1⟧)");
    // After a space, or after "~" where both spellings were, it stays the value as first written.
    expect(answer).toBe("⟦NAME1⟧: /home/⟦NAME2⟧/docs, ~⟦NAME1⟧/z, user=⟦NAME2⟧ (⟦NAME1⟧)");
    expect(vault.rehydrate(answer)).toBe("Kari: /home/kari/docs, ~Kari/z, user=kari (Kari)");
    // Placeholders the request did not have are left alone.
    expect(seen.restore("/home/⟦NAME7⟧ and /home/⟦EMAIL1⟧")).toBe(
      "/home/⟦NAME7⟧ and /home/⟦EMAIL1⟧",
    );
  });

  it("merges spellings after the redaction is cached", () => {
    const vault = new Vault();
    vault.protect("Kari", "NAME");
    expect(vault.redact("kari", [])).toBe("⟦NAME2⟧");
    expect(vault.redact("kari", [])).toBe("⟦NAME2⟧");
    expect(vault.redactForModel("kari", [])).toBe("⟦NAME1⟧");
    expect(vault.redactForModel("kari", [])).toBe("⟦NAME1⟧");
    expect(vault.redact("kari", [])).toBe("⟦NAME2⟧");
  });

  it("leaves numbers that fail their checksums alone", () => {
    const vault = new Vault();
    const text = "Order 4111 1111 1111 1112, id 15059012388, total 12345678, year 2026.";
    expect(vault.redact(text, builtinDetectors)).toBe(text);
  });

  it("protects names as whole words only", () => {
    const vault = new Vault();
    vault.protect("Ann", "NAME");
    expect(vault.redact("Ann and ann went to Annecy for an anniversary.", builtinDetectors)).toBe(
      "⟦NAME1⟧ and ⟦NAME2⟧ went to Annecy for an anniversary.",
    );
  });

  it("numbers on from saved entries and leaves unknown placeholders alone", () => {
    const vault = new Vault([{ value: "Bo", kind: "NAME", placeholder: "⟦NAME4⟧" }]);
    expect(vault.protect("Eli", "NAME")).toBe("⟦NAME5⟧");
    expect(vault.rehydrate("⟦NAME4⟧, ⟦NAME5⟧ and ⟦NAME9⟧")).toBe("Bo, Eli and ⟦NAME9⟧");
  });

  it("shows a value its owner made private to them alone, and forgets it for good", () => {
    const vault = new Vault();
    expect(vault.redact(`Mail ${EMAIL}`, builtinDetectors)).toBe("Mail ⟦EMAIL1⟧");
    // Private from now on, also where it was shown before: owned values hide written out, too.
    vault.protect(EMAIL, "EMAIL", "ann");
    vault.protect("Storgata 5", "PRIVATE", "bo");
    const text = `Mail ⟦EMAIL1⟧ at ${EMAIL}, meet at Storgata 5`;
    expect(vault.showTo("ann", text)).toBe(`Mail ${EMAIL} at ${EMAIL}, meet at ⟦PRIVATE1⟧`);
    expect(vault.showTo("bo", text)).toBe("Mail ⟦EMAIL1⟧ at ⟦EMAIL1⟧, meet at Storgata 5");
    expect(vault.showTo(undefined, text)).toBe("Mail ⟦EMAIL1⟧ at ⟦EMAIL1⟧, meet at ⟦PRIVATE1⟧");
    // Nobody can take a value someone else owns.
    vault.protect(EMAIL, "EMAIL", "bo");
    expect(vault.get("⟦EMAIL1⟧")?.owner).toBe("ann");
    // A value first seen with an owner gets it; one seen before keeps none.
    vault.redact(`${PHONE} and ${EMAIL}`, builtinDetectors, "bo");
    expect(vault.get("⟦PHONE1⟧")?.owner).toBe("bo");

    const before = vault.version;
    expect(vault.forget("⟦EMAIL1⟧")).toBe(true);
    expect(vault.version).toBeGreaterThan(before);
    expect(vault.forget("⟦EMAIL1⟧")).toBe(false);
    expect(vault.rehydrate("⟦EMAIL1⟧")).toBe("⟦EMAIL1⟧");
    expect(vault.showTo("ann", "⟦EMAIL1⟧")).toBe("⟦EMAIL1⟧");
    // Its number is never given to another value, and saved entries keep the tombstone.
    expect(vault.redact("Mail other@example.no", builtinDetectors)).toBe("Mail ⟦EMAIL2⟧");
    const saved = vault.takeUnsaved();
    expect(saved).toContainEqual({
      value: "",
      kind: "EMAIL",
      placeholder: "⟦EMAIL1⟧",
      owner: "ann",
      forgotten: true,
      hash: expect.stringMatching(/^[0-9a-f]{64}$/),
      words: 1,
    });
    expect(JSON.stringify(vault.entries)).not.toContain(EMAIL);
    const reopened = new Vault(vault.entries);
    expect(reopened.rehydrate("⟦EMAIL1⟧ ⟦EMAIL2⟧")).toBe("⟦EMAIL1⟧ other@example.no");
    // Written out again, it still never reaches the model: its old placeholder, still Ann's.
    expect(reopened.redact(`Mail ${EMAIL.toUpperCase()}.`, builtinDetectors, "bo")).toBe(
      "Mail ⟦EMAIL1⟧.",
    );
    expect(reopened.get("⟦EMAIL1⟧")?.owner).toBe("ann");
    expect(reopened.takeUnsaved()).toEqual([]);
  });

  it("hides a forgotten value nothing detects behind its placeholder, until protected again", () => {
    const vault = new Vault();
    vault.protect("Storgata 5", "PRIVATE", "ann");
    vault.protect("Vethjem", "PLACE", "ann");
    vault.forget("⟦PRIVATE1⟧");
    vault.forget("⟦PLACE1⟧");
    expect(vault.forgot("storgata  5")).toBe(true);
    expect(vault.redact("Meet at (Storgata 5), by Vethjems door", [])).toBe(
      "Meet at (⟦PRIVATE1⟧), by ⟦PLACE1⟧s door",
    );
    expect(vault.redact("Storgata 50 and Vethjemmet", [])).toBe("Storgata 50 and Vethjemmet");
    // Protected again on purpose, it is kept again, under a new placeholder.
    expect(vault.protect("Vethjem", "PLACE", "ann")).toBe("⟦PLACE2⟧");
    expect(vault.forgot("Vethjem")).toBe(false);
    expect(vault.redact("Vethjem", [])).toBe("⟦PLACE2⟧");
    expect(new Vault(vault.entries).redact("Vethjem, Storgata 5", [])).toBe("⟦PLACE2⟧, ⟦PRIVATE1⟧");
  });

  it("releases a value: no longer hidden, its placeholder put back, hidden again when asked", () => {
    const vault = new Vault();
    vault.protect("Sørumsand", "PLACE");
    const owned = vault.protect("Kari", "NAME", "p1");
    expect(vault.redact("Sørumsand", [])).toBe("⟦PLACE1⟧");
    expect(vault.release("⟦PLACE1⟧")).toBe(true);
    expect(vault.release(owned)).toBe(false);
    expect(vault.redact("Bor på Sørumsand, stored as ⟦PLACE1⟧.", [])).toBe(
      "Bor på Sørumsand, stored as Sørumsand.",
    );
    expect(vault.rehydrate("⟦PLACE1⟧")).toBe("Sørumsand");
    expect(vault.knows("Sørumsand")).toBe(false);
    const saved = new Vault(vault.entries);
    expect(saved.redact("Sørumsand", [])).toBe("Sørumsand");
    // Hidden again under its old placeholder; written another way, it gets a spelling of it.
    expect(saved.protect("sørumsand", "PLACE")).toBe("⟦PLACE2⟧");
    expect(saved.redact("Sørumsand", [])).toBe("⟦PLACE1⟧");
    expect(saved.rehydrate("⟦PLACE1⟧ ⟦PLACE2⟧")).toBe("Sørumsand sørumsand");
  });

  it("holds back a placeholder cut off at the end of a stream", () => {
    expect(withoutPartialPlaceholder("Hello ⟦NA")).toBe("Hello ");
    expect(withoutPartialPlaceholder("Hello ⟦NAME1⟧")).toBe("Hello ⟦NAME1⟧");
    expect(withoutPartialPlaceholder("math ⟦ x")).toBe("math ⟦ x");
    expect(withoutPartialPlaceholder("At ⟦PLACE:ho")).toBe("At ");
    expect(withoutPartialPlaceholder("At ⟦PLACE:home⟧")).toBe("At ⟦PLACE:home⟧");
  });

  it("names a placeholder, and tells two of one name apart", () => {
    const vault = new Vault();
    vault.protect("Oslo S", "PLACE");
    const home = vault.protectNamed("Storgata 5, Oslo", "PLACE", "home", "ann");
    expect(home).toBe("⟦PLACE:home⟧");
    expect(vault.protectNamed("Bakkeveien 2", "PLACE", "home", "bo")).toBe("⟦PLACE:home-2⟧");
    expect(vault.protect("Majorstuen", "PLACE")).toBe("⟦PLACE2⟧");
    expect(vault.redact("Bor i storgata 5,  Oslo.", [])).toBe("Bor i ⟦PLACE:home⟧.");
    expect(vault.rehydrate("Fra ⟦PLACE:home⟧ til ⟦PLACE1⟧")).toBe(
      "Fra Storgata 5, Oslo til Oslo S",
    );
    expect(vault.showTo("bo", "⟦PLACE:home⟧ Storgata 5, Oslo")).toBe("⟦PLACE:home⟧ ⟦PLACE:home⟧");
    expect(vault.showTo("ann", "⟦PLACE:home⟧")).toBe("Storgata 5, Oslo");
    expect(vault.protectNamed("storgata 5, oslo", "PLACE", "work", "ann")).toBe(home);
    expect(() => vault.protectNamed("Somewhere", "PLACE", "Home!", "ann")).toThrow();
    const reopened = new Vault(vault.entries);
    expect(reopened.rehydrate("⟦PLACE:home-2⟧")).toBe("Bakkeveien 2");
    expect(reopened.protect("Grünerløkka", "PLACE")).toBe("⟦PLACE3⟧");
  });

  it("gives a forgotten name back to its owner only", () => {
    const vault = new Vault();
    vault.protectNamed("Storgata 5", "PLACE", "home", "ann");
    vault.forget("⟦PLACE:home⟧");
    expect(vault.protectNamed("Bakkeveien 2", "PLACE", "home", "bo")).toBe("⟦PLACE:home-2⟧");
    expect(vault.protectNamed("Elvegata 9", "PLACE", "home", "ann")).toBe("⟦PLACE:home⟧");
    expect(vault.rehydrate("⟦PLACE:home⟧")).toBe("Elvegata 9");
    expect(vault.redact("Storgata 5", [])).toBe("Storgata 5");
  });
});

describe("redaction in a running assistant", () => {
  let dir: string;
  beforeEach(async () => {
    dir = await mkdtemp(join(tmpdir(), "nudge-privacy-"));
  });
  afterEach(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  function setup(extra: Partial<NudgeOptions> = {}) {
    const faux = fauxProvider({ tokensPerSecond: 400, tokenSize: { min: 1, max: 3 } });
    const models = createModels();
    models.setProvider(faux.provider);
    const sent: string[] = [];
    const record = (request: ModelContext) => sent.push(JSON.stringify(request));
    const options: NudgeOptions = {
      database: join(dir, "a.sqlite"),
      models,
      model: { provider: faux.provider.id, modelId: faux.getModel().id },
      ...extra,
    };
    return { faux, options, sent, record };
  }

  it("never sends a personal value: chat, tool round, and compaction", async () => {
    const seenByTool: unknown[] = [];
    const lookup = defineTool({
      name: "lookup_contact",
      description: "Look up a contact by email",
      parameters: Type.Object({ email: Type.String() }),
      execute: async (args) => {
        seenByTool.push(args.email);
        return { output: [{ type: "text", text: `Found Kari at ${args.email}, phone ${PHONE}` }] };
      },
    });
    const contacts = defineExtension({ name: "contacts", tools: [lookup] });
    const { faux, options, sent, record } = setup();
    faux.setResponses([
      (request) => {
        record(request);
        return fauxAssistantMessage(
          [fauxText("Looking up ⟦EMAIL1⟧."), fauxToolCall("lookup_contact", { email: "⟦EMAIL1⟧" })],
          {
            stopReason: "toolUse",
          },
        );
      },
      (request) => {
        record(request);
        return fauxAssistantMessage("I found ⟦NAME1⟧ at ⟦PHONE1⟧. Your IBAN is ⟦IBAN1⟧.");
      },
      (request) => {
        record(request);
        return fauxAssistantMessage("Summary: they asked about ⟦NAME1⟧ (⟦EMAIL1⟧).");
      },
    ]);
    const withTool = await createNudge(
      { ...options, extensions: [contacts], settings: { compaction: { keepRecentTokens: 1 } } },
      context,
    );
    await withTool.protect("Kari", "NAME");
    const author = { playerId: "p1", displayName: "Vegard", clientId: "c1" };
    const submission = await withTool.submit(
      LOBBY,
      { text: `Find ${EMAIL}. My IBAN is ${IBAN}, card ${CARD}, fnr ${FNR}.`, author },
      context,
    );
    const settled = await submission.wait(context);
    expect(settled.status).toBe("done");
    if (settled.status !== "done" || settled.type !== "input") throw new Error("unanswered");

    const lobby = await withTool.conversation(LOBBY, context);
    const answer = await lobby.commit((tx) => tx.entry(AssistantEntry, settled.answer), context);
    const answerText = JSON.stringify(answer?.model);
    // Stored as the model wrote it; people get the values back where they see it.
    expect(answerText).toContain("I found ⟦NAME1⟧ at ⟦PHONE1⟧. Your IBAN is ⟦IBAN1⟧.");
    expect(withTool.showTo("p1", "I found ⟦NAME1⟧ at ⟦PHONE1⟧. Your IBAN is ⟦IBAN1⟧.")).toBe(
      `I found Kari at ${PHONE}. Your IBAN is ${IBAN}.`,
    );
    // The tool acted on the value, and what it returned was stored without it.
    expect(seenByTool).toEqual([EMAIL]);
    const stored = JSON.stringify((await lobby.entries({}, 100, undefined, context)).items);
    for (const secret of SECRETS) expect(stored).not.toContain(secret);
    expect(stored).toContain("Found ⟦NAME1⟧ at ⟦EMAIL1⟧, phone ⟦PHONE1⟧");

    const compaction = await lobby.compact(undefined, context);
    const compacted = await withTool.harness.waitForTask(compaction, context);
    expect(compacted.state.outcome).toMatchObject({ status: "completed" });
    await withTool.close(context);

    expect(sent).toHaveLength(3);
    for (const request of sent) {
      for (const secret of SECRETS) expect(request).not.toContain(secret);
    }
    expect(sent[1]).toContain("⟦PHONE1⟧");
    // Nor who wrote it (ADR 32).
    for (const request of sent) expect(request).not.toMatch(/Vegard|Kari/);
  });

  it("gives a tool a name in its arguments as it was written", async () => {
    const seenByTool: string[] = [];
    const list = defineTool({
      name: "list_files",
      description: "List a folder",
      parameters: Type.Object({ path: Type.String() }),
      execute: async (args) => {
        seenByTool.push(args.path);
        return { output: [{ type: "text", text: `${args.path}: notes.txt` }] };
      },
    });
    const { faux, options, sent, record } = setup();
    faux.setResponses([
      (request) => {
        record(request);
        const path = /\/home\/⟦USERNAME\d+⟧\/docs/.exec(JSON.stringify(request))?.[0] ?? "";
        return fauxAssistantMessage([fauxToolCall("list_files", { path })], {
          stopReason: "toolUse",
        });
      },
      (request) => {
        record(request);
        return fauxAssistantMessage("It holds notes.txt.");
      },
    ]);
    const nudge = await createNudge(
      { ...options, extensions: [defineExtension({ name: "files", tools: [list] })] },
      context,
    );
    await nudge.protect("Kari", "NAME");
    const author = { playerId: "p1", displayName: "Vegard", clientId: "c1" };
    const settled = await (
      await nudge.submit(LOBBY, { text: "What is in /home/kari/docs, Kari?", author }, context)
    ).wait(context);
    expect(settled.status).toBe("done");
    // The user name has a placeholder of its own, so a path with it is never "/home/Kari".
    expect(seenByTool).toEqual(["/home/kari/docs"]);
    for (const request of sent) expect(request).not.toMatch(/kari/i);
    expect(sent[0]).toContain("What is in /home/⟦USERNAME1⟧/docs, ⟦NAME1⟧?");
    expect(sent[1]).toContain("/home/⟦USERNAME1⟧/docs: notes.txt");
    await nudge.close(context);
  });

  it("gives a tool only the private values the turn's sender may see", async () => {
    const seenByTool: string[] = [];
    const lookup = defineTool({
      name: "lookup",
      description: "Look something up",
      parameters: Type.Object({ query: Type.String() }),
      execute: async (args) => {
        seenByTool.push(args.query);
        return { output: [{ type: "text", text: "Nothing found." }] };
      },
    });
    const { faux, options } = setup();
    const nudge = await createNudge(
      { ...options, extensions: [defineExtension({ name: "lookup", tools: [lookup] })] },
      context,
    );
    const placeholder = await nudge.protect("Storgata 1", "PRIVATE", { owner: "ann" });
    expect(placeholder).toBe("⟦PRIVATE1⟧");
    for (const author of [
      { playerId: "bo", displayName: "Bo" },
      { playerId: "ann", displayName: "Ann" },
    ]) {
      faux.setResponses([
        fauxAssistantMessage([fauxToolCall("lookup", { query: placeholder })], {
          stopReason: "toolUse",
        }),
        fauxAssistantMessage("Nothing there."),
      ]);
      const settled = await (
        await nudge.submit(LOBBY, { text: "Look it up", author }, context)
      ).wait(context);
      expect(settled.status).toBe("done");
    }
    // The room is shared, but only Ann's turn acts on her value.
    expect(seenByTool).toEqual([placeholder, "Storgata 1"]);
    await nudge.close(context);
  });

  it("gives the tools of a public nudge the values of whoever scheduled it", async () => {
    const seenByTool: string[] = [];
    const lookup = defineTool({
      name: "lookup",
      description: "Look something up",
      parameters: Type.Object({ query: Type.String() }),
      execute: async (args) => {
        seenByTool.push(args.query);
        return { output: [{ type: "text", text: "Nothing found." }] };
      },
    });
    const { faux, options } = setup();
    const nudge = await createNudge(
      { ...options, extensions: [defineExtension({ name: "lookup", tools: [lookup] })] },
      context,
    );
    const placeholder = await nudge.protect("Storgata 1", "PRIVATE", { owner: "ann" });
    const ann = { playerId: "ann", displayName: "Ann" };
    const answer = [
      fauxAssistantMessage([fauxToolCall("lookup", { query: placeholder })], {
        stopReason: "toolUse",
      }),
      fauxAssistantMessage("Nothing there."),
    ];
    faux.setResponses([...answer, ...answer]);
    // One scheduled in Ann's public turn, one as nudges stored before they kept who scheduled them.
    const scheduled = [
      await inTurn({ by: ann }, () =>
        nudge.nudges.schedule(LOBBY, { message: "Look it up", fireAt: Date.now() + 50 }, context),
      ),
      await nudge.nudges.schedule(
        LOBBY,
        { message: "Look it up", fireAt: Date.now() + 50 },
        context,
      ),
    ];
    expect(scheduled[0]).toMatchObject({ scheduledBy: ann });
    expect(scheduled[0]?.privateTo).toBeUndefined();
    expect(scheduled[1]?.scheduledBy).toBeUndefined();
    const end = Date.now() + 5_000;
    while (seenByTool.length < 2 && Date.now() < end)
      await new Promise((resolve) => setTimeout(resolve, 20));
    await nudge.harness.waitForIdle(context);
    expect(seenByTool.sort()).toEqual([placeholder, "Storgata 1"].sort());
    await nudge.close(context);
  });

  it("checks a tool's arguments with the values put back, so a placeholder can stand in an enum", async () => {
    const seenByTool: string[] = [];
    const call = defineTool({
      name: "call_api",
      description: "Call an API",
      parameters: Type.Object({
        method: Type.Union(["GET", "POST"].map((m) => Type.Literal(m))),
        port: Type.Optional(Type.Number()),
      }),
      execute: async (args) => {
        seenByTool.push(`${args.method} ${args.port}`);
        return { output: [{ type: "text", text: "OK." }] };
      },
    });
    const { faux, options, sent, record } = setup();
    const nudge = await createNudge(
      { ...options, extensions: [defineExtension({ name: "api", tools: [call] })] },
      context,
    );
    // As if the local model took the method for an organisation's name.
    expect(await nudge.protect("POST", "ORG")).toBe("⟦ORG1⟧");
    expect(await nudge.protect("8080", "PORT")).toBe("⟦PORT1⟧");
    const results: string[] = [];
    for (const method of ["⟦ORG1⟧", "⟦ORG9⟧"]) {
      faux.setResponses([
        (request) => {
          record(request);
          return fauxAssistantMessage([fauxToolCall("call_api", { method, port: "⟦PORT1⟧" })], {
            stopReason: "toolUse",
          });
        },
        (request) => {
          const last = request.messages.at(-1);
          if (last?.role === "toolResult")
            results.push(
              last.content.map((block) => (block.type === "text" ? block.text : "")).join(""),
            );
          return fauxAssistantMessage("Done.");
        },
      ]);
      await (await nudge.submit(LOBBY, { text: "Post it" }, context)).wait(context);
    }
    expect(seenByTool).toEqual(["POST 8080"]);
    expect(results[0]).toBe("OK.");
    // A placeholder the vault doesn't know fails the tool's own check, and the tool never runs.
    expect(results[1]).toContain('Validation failed for tool "call_api"');
    // The model is offered the tool's own schema.
    expect(sent[0]).toContain('"const":"POST"');
    expect(sent[0]).not.toContain("x-nudge-placeholder");
    await nudge.close(context);
  });

  it("retries a request the provider turned away for now, its error passed through", async () => {
    const { faux, options } = setup({ settings: { retry: { baseDelayMs: 1 } } });
    faux.setResponses([
      fauxAssistantMessage([], { stopReason: "error", errorMessage: "429 Too Many Requests" }),
      fauxAssistantMessage("Hello."),
    ]);
    const nudge = await createNudge(options, context);
    const settled = await (await nudge.submit(LOBBY, { text: "Hi" }, context)).wait(context);
    expect(settled.status).toBe("done");
    expect(faux.state.callCount).toBe(2);
    await nudge.close(context);
  });

  it("gives a tool's models only the private values the turn's sender may see", async () => {
    const { faux, options } = setup();
    const answered: string[] = [];
    const draft = defineTool({
      name: "draft",
      description: "Draft a note",
      parameters: Type.Object({}),
      execute: async (_, api) => {
        const reply = await api.models.completeSimple(faux.getModel(), {
          messages: [{ role: "user", content: "Where to?", timestamp: 0 }],
        });
        answered.push(
          reply.content.map((block) => (block.type === "text" ? block.text : "")).join(""),
        );
        return { output: [{ type: "text", text: "Drafted." }] };
      },
    });
    const nudge = await createNudge(
      { ...options, extensions: [defineExtension({ name: "draft", tools: [draft] })] },
      context,
    );
    const placeholder = await nudge.protect("Storgata 1", "PRIVATE", { owner: "ann" });
    for (const author of [
      { playerId: "bo", displayName: "Bo" },
      { playerId: "ann", displayName: "Ann" },
    ]) {
      faux.setResponses([
        fauxAssistantMessage([fauxToolCall("draft", {})], { stopReason: "toolUse" }),
        fauxAssistantMessage(`Go to ${placeholder}.`),
        fauxAssistantMessage("Done."),
      ]);
      const settled = await (
        await nudge.submit(LOBBY, { text: "Draft it", author }, context)
      ).wait(context);
      expect(settled.status).toBe("done");
    }
    // The room is shared, but only Ann's turn gets her value back from the model.
    expect(answered).toEqual([`Go to ${placeholder}.`, "Go to Storgata 1."]);
    await nudge.close(context);
  });

  it("rewrites history from before placeholders were stored, and vacuums it out of the file", async () => {
    const { faux, options } = setup();
    faux.setResponses([fauxAssistantMessage("Noted, ⟦EMAIL1⟧.")]);
    const first = await createNudge(options, context);
    const author = { playerId: "p1", displayName: "Vegard" };
    await (await first.submit(LOBBY, { text: `Mail ${EMAIL}`, author }, context)).wait(context);
    await first.memory.remember(LOBBY, "placeholder", context);
    await first.close(context);
    // As an older Nudge stored it: the values written out.
    const raw = await openRawDatabase(options.database);
    for (const row of raw.all("SELECT id, record FROM entries") as { id: number; record: string }[])
      raw.run(
        "UPDATE entries SET record = ? WHERE id = ?",
        row.record.replaceAll("⟦EMAIL1⟧", EMAIL),
        row.id,
      );
    raw.close();
    const old = await createNudge(options, context);
    await old.harness.commit(async (tx) => {
      (await tx.doc(MemoryDoc, LOBBY, null)).facts[0]!.text = `Vegard is at ${PHONE}`;
    }, context);
    await old.close(context);

    expect(await redactHistory(options, createNudge, context)).toEqual({
      entries: expect.any(Number),
      documents: 1,
    });
    // The vault is the one place the values stay.
    const check = await openRawDatabase(options.database);
    const rows = JSON.stringify(check.all("SELECT record FROM entries"));
    check.close();
    expect(rows).not.toContain(EMAIL);
    expect(rows).toContain("⟦EMAIL1⟧");
    const reopened = await createNudge(options, context);
    expect((await reopened.memory.list(LOBBY, context))[0]!.text).toBe("⟦NAME1⟧ is at ⟦PHONE1⟧");
    expect(reopened.showTo("p1", "Vegard is at ⟦PHONE1⟧")).toBe(`Vegard is at ${PHONE}`);
    // Forgetting a value now takes it out of every copy.
    await reopened.forgetValue("⟦EMAIL1⟧");
    await reopened.close(context);
    const after = (await readFile(options.database)).toString("latin1");
    const wal = await readFile(`${options.database}-wal`).then(
      (b) => b.toString("latin1"),
      () => "",
    );
    expect(after + wal).not.toContain(EMAIL);
  });

  it("rewrites history stored under older detectors once, thinking included", async () => {
    const { faux, options } = setup();
    faux.setResponses([
      fauxAssistantMessage([
        { ...fauxThinking("They can be reached at ⟦PHONE1⟧."), thinkingSignature: "sig" },
        fauxText("Noted."),
      ]),
    ]);
    const first = await createNudge(options, context);
    const text = `Ring meg på ${PHONE}, fnr ${FNR}.`;
    await (await first.submit(LOBBY, { text }, context)).wait(context);
    await first.close(context);
    // As a Nudge with fewer detectors stored it.
    const raw = await openRawDatabase(options.database);
    for (const row of raw.all("SELECT id, record FROM entries") as { id: number; record: string }[])
      raw.run(
        "UPDATE entries SET record = ? WHERE id = ?",
        row.record.replaceAll("⟦PHONE1⟧", PHONE).replaceAll("⟦NATIONALID1⟧", FNR),
        row.id,
      );
    raw.close();

    expect(await redactWhenOutdated(options, createNudge, context)).toMatchObject({
      entries: expect.any(Number),
    });
    expect(await redactWhenOutdated(options, createNudge, context)).toBeUndefined();
    const check = await openRawDatabase(options.database);
    const rows = JSON.stringify(check.all("SELECT record FROM entries"));
    check.close();
    for (const value of [PHONE, FNR]) expect(rows).not.toContain(value);
    expect(rows).toContain("They can be reached at ⟦PHONE1⟧.");
    // Changed thinking can't be replayed as signed.
    expect(rows).not.toContain('"thinkingSignature":"sig"');
  });

  it("makes places readable once, in requests from stored history too", async () => {
    const { faux, options, sent, record } = setup();
    faux.setResponses([
      fauxAssistantMessage("Noted."),
      (request) => {
        record(request);
        return fauxAssistantMessage("ok");
      },
    ]);
    const first = await createNudge(options, context);
    await first.protect("Sørumsand", "PLACE");
    await first.protect("Hemmelig", "PRIVATE");
    await first.protect(EMAIL, "EMAIL");
    await (
      await first.submit(LOBBY, { text: `Bor på Sørumsand, Hemmelig, ${EMAIL}` }, context)
    ).wait(context);
    // As a vault from before ADR 15 was stored.
    await first.harness.commit(async (tx) => {
      delete (await tx.doc(VaultDoc)).readable;
    }, context);
    await first.close(context);

    const second = await createNudge(options, context);
    expect(second.redact("Sørumsand Hemmelig")).toBe("Sørumsand ⟦PRIVATE1⟧");
    await (await second.submit(LOBBY, { text: "hvor bor jeg?" }, context)).wait(context);
    await second.close(context);
    expect(sent[0]).toContain("Bor på Sørumsand, ⟦PRIVATE1⟧, ⟦EMAIL1⟧");
    expect(sent[0]).not.toContain("⟦PLACE1⟧");
  });

  it("keeps placeholders across a restart", async () => {
    const { faux, options } = setup();
    faux.setResponses([fauxAssistantMessage("ok"), fauxAssistantMessage("ok")]);
    const first = await createNudge(options, context);
    expect(await first.protect("Oslo Gate 1", "ADDRESS")).toBe("⟦ADDRESS1⟧");
    expect(first.redact(`mail ${EMAIL}`)).toBe("mail ⟦EMAIL1⟧");
    await (await first.submit(LOBBY, { text: "hi" }, context)).wait(context);
    await first.close(context);

    const second = await createNudge(options, context);
    expect(second.redact(`${EMAIL} lives at Oslo Gate 1`)).toBe("⟦EMAIL1⟧ lives at ⟦ADDRESS1⟧");
    await second.close(context);
  });

  it("streams placeholders whole, even when a chunk splits one", async () => {
    const { faux, options } = setup();
    faux.setResponses([fauxAssistantMessage("Dear Vegard, your mail ⟦EMAIL1⟧ is set.")]);
    const nudge = await createNudge(
      { ...options, settings: { progress: { partialIntervalMs: 1 } } },
      context,
    );
    const stream = await nudge.attach(LOBBY, context);
    const partials: string[] = [];
    stream.start(async (events) => {
      for (const event of events) {
        // Chunks that came close together may arrive with the message's or the block's start.
        if (event.type === "message_start" && event.message.role === "assistant")
          for (const block of event.message.content)
            if (block.type === "text") partials.push(block.text);
        if (event.type === "message_update") {
          for (const change of event.changes)
            if (change.type === "text_delta") partials.push(change.delta);
            else if (change.type === "text_start" && change.block.type === "text")
              partials.push(change.block.text);
        }
      }
    });
    await nudge.protect(EMAIL, "EMAIL");
    const author = { playerId: "p1", displayName: "Vegard" };
    await (await nudge.submit(LOBBY, { text: "status?", author }, context)).wait(context);
    await nudge.harness.waitForIdle(context);
    await stream.stop();
    // Viewers fill the values in, so a placeholder never arrives in pieces.
    let shown = "";
    for (const delta of partials) {
      shown += delta;
      expect(shown.lastIndexOf("⟦")).toBeLessThanOrEqual(shown.lastIndexOf("⟧"));
    }
    // A fast answer may come whole, without deltas, and the last words only with the finished
    // message; what streamed is a start of it either way.
    const answer = "Dear Vegard, your mail ⟦EMAIL1⟧ is set.";
    expect(answer.startsWith(shown)).toBe(true);
    expect(nudge.showTo("p1", answer)).toBe(`Dear Vegard, your mail ${EMAIL} is set.`);
    await nudge.close(context);
  });
});

describe("matching what the vault knows", () => {
  it("falls back to a shorter value where a longer one doesn't fit", () => {
    const vault = new Vault();
    vault.protect("Ann", "NAME");
    vault.protect("Ann Berg", "NAME");
    expect(vault.redact("Ann Berg and Ann Bergen came.", [])).toBe(
      "⟦NAME2⟧ and ⟦NAME1⟧ Bergen came.",
    );
  });

  it("takes possessives and other whitespace", () => {
    const vault = new Vault();
    vault.protect("Ann Berg", "NAME");
    vault.protect("Sørumsand", "PLACE");
    vault.protect("kjeks", "PRIVATE");
    const text = "Anns bil, Ann Berg, Ann  Berg, Ann\nBerg, Sørumsands skole, kjekss";
    // Each way of writing it has its own placeholder, so it comes back as written.
    const redacted = vault.redact(text, []);
    expect(redacted).toBe("Anns bil, ⟦NAME1⟧, ⟦NAME2⟧, ⟦NAME3⟧, ⟦PLACE1⟧s skole, kjekss");
    expect(vault.rehydrate(redacted)).toBe(text);
  });

  it("hides players' names, whole and in parts, and not everyday words", async () => {
    const nudge = await createNudge(
      {
        database: ":memory:",
        models: createModels(),
        model: { provider: "faux", modelId: "faux-1" },
      },
      context,
    );
    await nudge.players.invite("Vegard Svendsen", context);
    expect(nudge.redact("Vegard sa at Svendsens bil står i /home/vegard.")).toBe(
      "⟦NAME2⟧ sa at ⟦NAME3⟧s bil står i /home/⟦USERNAME1⟧.",
    );
    // "Bo" is a name only as written, and an agent's name is no person's.
    await nudge.players.invite("Bo", context);
    await nudge.players.invite("Planner (agent)", context);
    expect(nudge.redact("Bo vil bo her. The agent is a Planner.")).toBe(
      "⟦NAME4⟧ vil bo her. The agent is a Planner.",
    );
    await nudge.close(context);
  });
});

describe("thinking", () => {
  const assistant = (thinking: string, signature?: string) => ({
    role: "assistant" as const,
    content: [
      {
        type: "thinking" as const,
        thinking,
        ...(signature === undefined ? {} : { thinkingSignature: signature }),
      },
      { type: "text" as const, text: "Ok." },
    ],
    api: "faux",
    provider: "faux",
    model: "faux-1",
    usage: {
      input: 0,
      output: 0,
      cacheRead: 0,
      cacheWrite: 0,
      totalTokens: 0,
      cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 },
    },
    stopReason: "stop" as const,
    timestamp: 0,
  });
  const user = (text: string) => ({ role: "user" as const, content: text, timestamp: 0 });

  it("hides a value found late in a request where it was written out earlier", async () => {
    const { redactContext } = await import("../src/privacy/redact.ts");
    const vault = new Vault();
    const redacted = redactContext(
      { messages: [user("Har Vethjem ledig tid?"), user("Vethjem dyreklinikk: åpent 8–16.")] },
      vault,
      quasiIdentifierDetectors,
    );
    expect(JSON.stringify(redacted)).not.toContain("Vethjem");
  });

  it("drops thinking from earlier turns, unsigned thinking, and thinking with values", async () => {
    const { redactContext } = await import("../src/privacy/redact.ts");
    const vault = new Vault();
    vault.protect("Sørumsand", "PLACE");
    const redacted = redactContext(
      {
        messages: [
          user("Hvor bor jeg?"),
          assistant("He lives near Sørumsand.", "sig1"),
          user("Og nå?"),
          assistant("Plain thinking without a value.", "sig2"),
          assistant("Unsigned thinking."),
          assistant("Still near Sørumsand.", "sig3"),
        ],
      },
      vault,
      builtinDetectors,
    );
    const thinking = redacted.messages.map((message) =>
      message.role === "assistant"
        ? message.content.flatMap((block) => (block.type === "thinking" ? [block.thinking] : []))
        : null,
    );
    expect(thinking).toEqual([null, [], null, ["Plain thinking without a value."], [], []]);
    expect(JSON.stringify(redacted)).not.toContain("Sørumsand");
  });
});
