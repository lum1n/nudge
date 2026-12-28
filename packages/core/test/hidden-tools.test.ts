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

it("refuses a date with the day first and dashes rather than misread it", async () => {
  const result = await ask("Hei", fauxToolCall("age", { born: "14-06-2017" }), "Ok.");
  expect(result.got).toContain("YYYY-MM-DD");
});
