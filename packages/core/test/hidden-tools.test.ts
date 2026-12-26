import { BACKGROUND_CONTEXT as context } from "@earendil-works/chord/context";
import type { Context } from "@earendil-works/pi-ai";
import { createModels } from "@earendil-works/pi-ai/models";
import {
  fauxAssistantMessage,
  fauxProvider,
  fauxToolCall,
} from "@earendil-works/pi-ai/providers/faux";
import { expect, it } from "vitest";
import { createNudge, LOBBY } from "../src/index.ts";

async function ask(said: string, call: ReturnType<typeof fauxToolCall>, answer: string) {
  const faux = fauxProvider();
  const models = createModels();
  models.setProvider(faux.provider);
  const sent: Context[] = [];
  faux.setResponses([
    fauxAssistantMessage([call], { stopReason: "toolUse" }),
    fauxAssistantMessage(answer),
  ]);
  const nudge = await createNudge(
    {
      database: ":memory:",
      models,
      model: { provider: faux.provider.id, modelId: faux.getModel().id },
      timeZone: "Europe/Oslo",
      now: () => Date.parse("2026-12-26T12:00:00Z"),
      privacy: { onRequest: (request) => void sent.push(structuredClone(request.context)) },
    },
    context,
  );
  await (await nudge.submit(LOBBY, { text: said }, context)).wait(context);
  const view = await nudge.modelView(LOBBY, context);
  const shown = nudge.showTo(undefined, view.at(-1)!.text);
  await nudge.close(context);
  const result = sent.at(-1)!.messages.findLast((m) => m.role === "toolResult")!;
  const block = result.content[0]!;
  return { shown, got: typeof block === "object" && block.type === "text" ? block.text : "" };
}

const note = " You don't see the number: to compare it with a limit, call again with at_least.";

it.each([
  [
    "born 14 June 2017",
    { born: "⟦BIRTHYEAR1⟧-06-14" },
    `⟦AGE1⟧ years old on 2026-12-26.${note}`,
    "9",
  ],
  [
    "born 14 June 2017",
    { born: "⟦BIRTHYEAR1⟧-06-14", on: "2027-06-14" },
    `⟦AGE1⟧ years old on 2027-06-14.${note}`,
    "10",
  ],
  [
    "born 14 June 2017",
    { born: "⟦BIRTHYEAR1⟧-06-14", at_least: 12 },
    "⟦AGE1⟧ years old on 2026-12-26. That is younger than 12.",
    "9",
  ],
  ["født 3. mai 1958", { born: "3. mai ⟦BIRTHYEAR1⟧", turns: 70 }, "Turns 70 in ⟦YEAR1⟧.", "2028"],
])("works out ages from %j without the model seeing them", async (said, args, got, value) => {
  const result = await ask(
    `Emma, ${said}`,
    fauxToolCall("age", args),
    `It is ${/⟦\w+⟧/.exec(got)![0]}.`,
  );
  expect(result).toEqual({ got, shown: `It is ${value}.` });
});

it("sorts names by what they are, and gives their placeholders back", async () => {
  const result = await ask(
    "Guests: Sigrid, Anders og Nora",
    fauxToolCall("sort_names", { names: ["⟦NAME1⟧", "⟦NAME2⟧", "⟦NAME3⟧"] }),
    "⟦NAME2⟧ first.",
  );
  expect(result).toEqual({ got: "⟦NAME2⟧\n⟦NAME3⟧\n⟦NAME1⟧", shown: "Anders first." });
});

it("asks for a date it can read", async () => {
  const result = await ask("Hei", fauxToolCall("age", { born: "last year" }), "Ok.");
  expect(result.got).toContain("YYYY-MM-DD");
});

it.each([
  // The day before a birthday, and on it.
  [{ born: "2017-12-27" }, "8"],
  [{ born: "2017-12-26" }, "9"],
  [{ born: "2026-12-26" }, "0"],
  // Norwegian and English ways to write a date; two digits are never a year to come.
  [{ born: "14.06.2017" }, "9"],
  [{ born: "14. des. 2017" }, "9"],
  [{ born: "14. sept. 2017" }, "9"],
  [{ born: "3 May 58" }, "68"],
  [{ born: "3.5.26" }, "0"],
  [{ born: "3.5.27" }, "99"],
  [{ born: "2017-06-14", on: "13. juni 2027" }, "9"],
])("counts whole years for %j", async (args, years) => {
  const result = await ask("Hei", fauxToolCall("age", args), "⟦AGE1⟧");
  expect(result.got).toMatch(/^⟦AGE1⟧ years old on /);
  expect(result.shown).toBe(years);
});

it.each([
  [9, "That is 9 or older."],
  [10, "That is younger than 10."],
])("compares an age with the limit %i itself", async (limit, answer) => {
  const call = fauxToolCall("age", { born: "2017-06-14", at_least: limit });
  expect((await ask("Hei", call, "Ok.")).got).toContain(answer);
});

it.each([
  [{ born: "2017-13-01" }, "Give the birth date"],
  [{ born: "14 Foo 2017" }, "Give the birth date"],
  [{ born: "2017-06-14", on: "tomorrow" }, "Give `on`"],
  [{ born: "2017-06-14", on: "2016-06-14" }, "before the birth date"],
])("gives no age for %j", async (args, error) => {
  const { got } = await ask("Hei", fauxToolCall("age", args), "Ok.");
  expect(got).toContain(error);
  expect(got).not.toContain("⟦AGE");
});

it("sorts as Norwegian does, numbers by size, and leaves what isn't hidden as it is", async () => {
  const names = ["Østfold", "Rom 10", "Ålesund", "Rom 9", "Ærfugl"];
  const { got } = await ask("Hei", fauxToolCall("sort_names", { names }), "Ok.");
  expect(got).toBe("Rom 9\nRom 10\nÆrfugl\nØstfold\nÅlesund");
});
