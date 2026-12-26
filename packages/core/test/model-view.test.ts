import { BACKGROUND_CONTEXT } from "@earendil-works/chord/context";
import { createModels } from "@earendil-works/pi-ai/models";
import type { Context } from "@earendil-works/pi-ai";
import {
  fauxAssistantMessage,
  fauxProvider,
  fauxToolCall,
} from "@earendil-works/pi-ai/providers/faux";
import { describe, expect, it } from "vitest";
import { createNudge, defineNudgeExtension, defineTool, LOBBY, Type } from "../src/index.ts";

const context = BACKGROUND_CONTEXT;

describe("model view", () => {
  it("shows the room as the provider gets it: placeholders, never the hidden values", async () => {
    const faux = fauxProvider();
    const models = createModels();
    models.setProvider(faux.provider);
    faux.setResponses([fauxAssistantMessage("Noted, I'll remember Storgata 5.")]);
    const nudge = await createNudge(
      {
        database: ":memory:",
        models,
        model: { provider: faux.provider.id, modelId: faux.getModel().id },
      },
      context,
    );
    await nudge.players.invite("Ann", context);
    const placeholder = await nudge.protect("Storgata 5", "ADDRESS");
    const author = { playerId: "ann", displayName: "Ann" };
    await (
      await nudge.submit(LOBBY, { text: "I live at Storgata 5", author }, context)
    ).wait(context);

    const view = await nudge.modelView(LOBBY, context);
    const text = JSON.stringify(view);
    expect(text).not.toContain("Storgata 5");
    // The prompt's sections are there: who the assistant is, who is in the room (by placeholder, ADR 32).
    const system = view.find((m) => m.role === "system")!.text;
    expect(system).toContain("You are Nudge");
    expect(system).toContain("People who can read this conversation: ⟦NAME1⟧.");
    expect(system).toMatch(/\[tools added: .*schedule_nudge/);
    expect(view.find((m) => m.role === "user")?.text).toMatch(
      new RegExp(`^⟦NAME1⟧ \\(\\d\\d:\\d\\d\\): I live at ${placeholder}$`),
    );
    expect(view.find((m) => m.role === "assistant")?.text).toBe(
      `Noted, I'll remember ${placeholder}.`,
    );
    await nudge.close(context);
  });

  it("hides who and where, keeps places and public pages, and shows exactly what was sent", async () => {
    const faux = fauxProvider();
    const models = createModels();
    models.setProvider(faux.provider);
    const sent: Context[] = [];
    const page = "Kiwi Storo, Storgata 9. Written by Emma Lund on smallpaper.no.";
    const lookup = defineTool({
      name: "lookup",
      description: "Search the web",
      parameters: Type.Object({ to: Type.String() }),
      execute: async (args) => {
        given.push(args.to);
        return { output: [{ type: "text", text: page }] };
      },
    });
    const given: string[] = [];
    const said =
      "Torunn Myhre, født 3. mai 1958, bor i Kirkeveien 12, 0368 Oslo. Tog fra Lillestrøm til Oslo S? Se hass.kjeks.dev.";
    faux.setResponses([
      (request) => {
        const last = JSON.stringify(request.messages.findLast((m) => m.role === "user"));
        return fauxAssistantMessage(
          [fauxToolCall("lookup", { to: /⟦ADDRESS\d+⟧/.exec(last)?.[0] ?? "" })],
          { stopReason: "toolUse" },
        );
      },
      fauxAssistantMessage("See smallpaper.no and ⟦DOMAIN1⟧."),
      fauxAssistantMessage("Ok."),
    ]);
    const web = defineNudgeExtension({
      name: "web",
      version: "1",
      setup: () => ({ tools: [lookup], publicTools: ["lookup"] }),
    });
    const nudge = await createNudge(
      {
        database: ":memory:",
        models,
        model: { provider: faux.provider.id, modelId: faux.getModel().id },
        extensions: [{ extension: web }],
        privacy: { onRequest: ({ context }) => sent.push(structuredClone(context)) },
      },
      context,
    );
    const vegard = (await nudge.players.invite("Vegard", context)).player;
    const author = { playerId: vegard.id, displayName: "Vegard" };
    const say = async (text: string) =>
      (await nudge.submit(LOBBY, { text, author }, context)).wait(context);
    await say(said);
    await say("Takk, hilsen Vegard");

    const all = JSON.stringify(sent);
    expect(all).not.toMatch(/Vegard|Torunn|Myhre|1958|Kirkeveien|hass\.kjeks/);
    // Enough to plan the trip, note the birthday and read the page; the tool got the address.
    expect(all).toContain("Tog fra Lillestrøm til Oslo S?");
    expect(all).toContain("født 3. mai ⟦BIRTHYEAR1⟧");
    expect(all).toContain(page);
    expect(all).toContain("See smallpaper.no and ⟦DOMAIN1⟧.");
    expect(given).toEqual(["Kirkeveien 12"]);
    expect(all).toContain("bor i ⟦ADDRESS1⟧, ⟦POSTCODE1⟧ Oslo");

    // The view is what went out, not redacted once more for show.
    const view = await nudge.modelView(LOBBY, context, vegard.id);
    for (const message of sent.at(-1)!.messages.filter((m) => m.role === "user"))
      expect(view.map((m) => m.text)).toContain(
        typeof message.content === "string"
          ? message.content
          : message.content.map((b) => (b.type === "text" ? b.text : "")).join("\n"),
      );
    expect(JSON.stringify(view)).not.toMatch(/Vegard|Torunn|1958|Kirkeveien/);
    // People still read it all.
    expect(nudge.showTo(vegard.id, nudge.redact(said))).toBe(said);
    await nudge.close(context);
  });

  it("hides people on web pages but not the sites' hosts, and authors who are no players", async () => {
    const faux = fauxProvider();
    const models = createModels();
    models.setProvider(faux.provider);
    const sent: Context[] = [];
    const browse = defineTool({
      name: "browse",
      description: "Read a page",
      parameters: Type.Object({}),
      execute: async () => ({
        output: [{ type: "text", text: "Emma Lund, smallpaper.no, emma@example.com" }],
      }),
    });
    faux.setResponses([
      fauxAssistantMessage([fauxToolCall("browse", {})], { stopReason: "toolUse" }),
      fauxAssistantMessage("Ok."),
    ]);
    const web = defineNudgeExtension({
      name: "web",
      version: "1",
      setup: () => ({ tools: [browse], webTools: ["browse"] }),
    });
    const nudge = await createNudge(
      {
        database: ":memory:",
        models,
        model: { provider: faux.provider.id, modelId: faux.getModel().id },
        extensions: [{ extension: web }],
        privacy: { onRequest: (request) => void sent.push(structuredClone(request.context)) },
      },
      context,
    );
    // Passed on by a host, such as a chat bridge.
    const author = { playerId: "bridge-1", displayName: "Xylia Qvam" };
    await (await nudge.submit(LOBBY, { text: "Read it", author }, context)).wait(context);
    const result = sent.at(-1)!.messages.findLast((m) => m.role === "toolResult")!;
    expect(JSON.stringify(result.content)).toMatch(/⟦NAME\d+⟧, smallpaper\.no, ⟦EMAIL1⟧/);
    expect(JSON.stringify(sent)).not.toMatch(/Emma|Lund|Xylia|Qvam/);
    await nudge.close(context);
  });
});
