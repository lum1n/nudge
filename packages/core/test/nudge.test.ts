import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { BACKGROUND_CONTEXT } from "@earendil-works/chord/context";
import type { Context as ModelContext } from "@earendil-works/pi-ai";
import { createModels } from "@earendil-works/pi-ai/models";
import { fauxAssistantMessage, fauxProvider } from "@earendil-works/pi-ai/providers/faux";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { createNudge, LOBBY, MESSAGE_ENTRY, type NudgeOptions } from "../src/index.ts";

const context = BACKGROUND_CONTEXT;

function setup() {
  const faux = fauxProvider();
  const models = createModels();
  models.setProvider(faux.provider);
  const requests: ModelContext[] = [];
  const answer = (text: string) => (request: ModelContext) => {
    requests.push(request);
    return fauxAssistantMessage(text);
  };
  return {
    faux,
    models,
    requests,
    answer,
    model: { provider: faux.provider.id, modelId: faux.getModel().id },
  };
}

describe("Nudge", () => {
  let dir: string;
  beforeEach(async () => {
    dir = await mkdtemp(join(tmpdir(), "nudge-"));
  });
  afterEach(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  it("answers in the lobby and keeps it across a reopen", async () => {
    const { faux, models, model, answer, requests } = setup();
    faux.setResponses([answer("Paris.")]);
    const options: NudgeOptions = {
      database: join(dir, "assistant.sqlite"),
      models,
      model,
      displayName: "Robin",
    };

    const nudge = await createNudge(options, context);
    const submission = await nudge.submit(LOBBY, { text: "Capital of France?" }, context);
    expect((await submission.wait(context)).status).toBe("done");
    const lobbyId = (await nudge.rooms.get(LOBBY, context))?.conversationId;
    expect(lobbyId).toBe((await nudge.harness.root(context)).id);
    await nudge.close(context);

    expect(requests[0]?.systemPrompt ?? JSON.stringify(requests[0]?.messages)).toContain(
      "You are Robin",
    );

    const reopened = await createNudge(options, context);
    expect((await reopened.rooms.get(LOBBY, context))?.conversationId).toBe(lobbyId);
    const view = await (await reopened.conversation(LOBBY, context)).context(context);
    expect(view.messages.map((m) => m.role)).toEqual(expect.arrayContaining(["user", "assistant"]));
    await reopened.close(context);
  });

  it("tells the model the style and autonomy it was set to, concise and balanced by default", async () => {
    const prompt = async (options: Partial<NudgeOptions>) => {
      const { faux, models, model, answer, requests } = setup();
      faux.setResponses([answer("Ok.")]);
      const nudge = await createNudge({ database: ":memory:", models, model, ...options }, context);
      await (await nudge.submit(LOBBY, { text: "News?" }, context)).wait(context);
      await nudge.close(context);
      return requests[0]?.systemPrompt ?? JSON.stringify(requests[0]?.messages);
    };
    const defaults = await prompt({});
    expect(defaults).toContain("as few words as do the job");
    expect(defaults).toContain("Ask only when a wrong guess is costly");
    expect(defaults).toContain("try the next way yourself");
    expect(defaults).toContain("Approvals the tools ask for");
    const set = await prompt({ style: "detailed", autonomy: "independent" });
    expect(set).toContain("Answer first, then explain");
    expect(set).toContain("Make the calls yourself");
    expect(set).toContain("Approvals the tools ask for");
  });

  it("tells the model who wrote a message, and when, and stores the author", async () => {
    const { faux, models, model, answer, requests } = setup();
    faux.setResponses([answer("Hi Ann.")]);
    const now = () => Date.UTC(2026, 9, 22, 12, 45);
    const nudge = await createNudge(
      { database: ":memory:", models, model, timeZone: "Europe/Oslo", now },
      context,
    );
    const author = { playerId: "p1", displayName: "Ann", clientId: "c1" };
    await (
      await nudge.submit(LOBBY, { text: "hello", author, requestId: "r1" }, context)
    ).wait(context);

    const users = requests[0]!.messages.filter((m) => m.role === "user");
    expect(JSON.stringify(users.at(-1))).toContain("⟦NAME1⟧ (14:45): hello");
    const lobby = await nudge.conversation(LOBBY, context);
    const entries = (await lobby.entries({}, 50, undefined, context)).items;
    const message = entries.find((entry) => entry.kind === MESSAGE_ENTRY);
    expect(message?.data).toMatchObject({
      text: "hello",
      playerId: "p1",
      displayName: "Ann",
      clientId: "c1",
      requestId: "r1",
    });
    await nudge.close(context);
  });

  it("scopes request ids to the client that sent them", async () => {
    const { faux, models, model } = setup();
    faux.setResponses([fauxAssistantMessage("1"), fauxAssistantMessage("2")]);
    const nudge = await createNudge({ database: ":memory:", models, model }, context);
    const ann = { playerId: "p1", displayName: "Ann", clientId: "c1" };
    const bo = { playerId: "p2", displayName: "Bo", clientId: "c2" };
    const first = await nudge.submit(LOBBY, { text: "hi", author: ann, requestId: "r1" }, context);
    const again = await nudge.submit(LOBBY, { text: "hi", author: ann, requestId: "r1" }, context);
    const other = await nudge.submit(LOBBY, { text: "yo", author: bo, requestId: "r1" }, context);
    expect(again.id).toBe(first.id);
    expect(other.id).not.toBe(first.id);
    await other.wait(context);
    await nudge.close(context);
  });

  it("follows a model change in the config on reopen", async () => {
    const { faux, models, model } = setup();
    faux.setResponses([]);
    const database = join(dir, "a.sqlite");
    await (await createNudge({ database, models, model }, context)).close(context);
    const other = { ...model, modelId: "other" };
    const nudge = await createNudge(
      { database, models, model: other, instructions: "Speak Norwegian." },
      context,
    );
    const agent = await (await nudge.conversation(LOBBY, context)).agent(context);
    expect(agent.model).toEqual(other);
    expect(agent.instructions).toBe("Speak Norwegian.");
    await nudge.close(context);
  });
});
