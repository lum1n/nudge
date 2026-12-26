import { existsSync } from "node:fs";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import {
  BACKGROUND_CONTEXT,
  createNudge,
  LOBBY,
  type ModelContext,
  type Nudge,
  SecretStore,
  untrustedData,
} from "@nudge/core";
import {
  createModels,
  fauxAssistantMessage,
  fauxProvider,
  fauxText,
  fauxToolCall,
} from "@nudge/core/testing";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import mcp, {
  fillVariables,
  imageWarnings,
  needsApproval,
  type PanelInput,
  type PanelOutput,
  passesImages,
  sandboxWarnings,
  toolName,
} from "../src/index.ts";
import { addServer, RoomServersDoc } from "../src/rooms.ts";
import { fakeOAuthServer } from "./fake-oauth.ts";

const context = BACKGROUND_CONTEXT;
const FAKE = join(import.meta.dirname, "fake-server.mjs");
/** What the sandbox has to show the fake server: node's installation and the server's file. */
const READABLE = [dirname(dirname(process.execPath)), import.meta.dirname];
const author = { playerId: "owner", displayName: "Vegard" };

/** The tools and prompt in effect at the end of a request; changes come as later system messages. */
function current(request: ModelContext | undefined): { tools: string[]; prompt: string } {
  const tools = new Set<string>();
  const sections: Record<string, string> = {};
  for (const message of request?.messages ?? []) {
    if (message.role !== "system") continue;
    for (const tool of message.toolsAdded ?? []) tools.add(tool.name);
    for (const tool of message.toolsRemoved ?? []) tools.delete(tool.name);
    for (const [key, text] of Object.entries(message.sections ?? {}))
      if (text === null) delete sections[key];
      else sections[key] = text;
  }
  return { tools: [...tools], prompt: Object.values(sections).join("\n") };
}

function lastToolResult(request: ModelContext): string {
  const message = request.messages.findLast((m) => m.role === "toolResult");
  return (message?.content ?? []).map((part) => (part.type === "text" ? part.text : "")).join("");
}

/** The text inside a result marked as untrusted data from `source`. */
function inside(text: string | undefined, source: string): string {
  const open = `<untrusted-data source="${source}">\n`;
  const close = "\n</untrusted-data>";
  if (text === undefined || !text.startsWith(open) || !text.endsWith(close))
    throw new Error(`not marked as from ${source}: ${text}`);
  return text.slice(open.length, -close.length);
}

describe("mcp", () => {
  let dir: string;
  let nudge: Nudge | undefined;
  beforeEach(async () => {
    dir = await mkdtemp(join(tmpdir(), "nudge-mcp-"));
    process.env.NUDGE_MCP_TEST_TOKEN = "t0ken";
    process.env.NUDGE_MCP_TEST_SECRET = "must-not-pass";
  });
  afterEach(async () => {
    await nudge?.close(context);
    nudge = undefined;
    await rm(dir, { recursive: true, force: true });
  });

  async function open(servers: Record<string, unknown>) {
    const faux = fauxProvider();
    const models = createModels();
    models.setProvider(faux.provider);
    const requests: ModelContext[] = [];
    const outputs: string[] = [];
    nudge = await createNudge(
      {
        database: join(dir, "a.sqlite"),
        models,
        model: { provider: faux.provider.id, modelId: faux.getModel().id },
        extensions: [{ extension: mcp, settings: { servers, readable: READABLE } }],
      },
      context,
    );
    const call = (name: string, args: Parameters<typeof fauxToolCall>[1]) => (r: ModelContext) => {
      requests.push(r);
      return fauxAssistantMessage([fauxToolCall(name, args)], { stopReason: "toolUse" });
    };
    const done = (r: ModelContext) => {
      requests.push(r);
      outputs.push(lastToolResult(r));
      return fauxAssistantMessage([fauxText("Done.")]);
    };
    const say = async (text: string) => {
      const settled = await (await nudge!.submit(LOBBY, { text, author }, context)).wait(context);
      if (settled.status !== "done") throw new Error(JSON.stringify(settled));
    };
    return { faux, requests, outputs, call, done, say, nudge };
  }

  /** A client of the MCP panel of a room, the lobby by default, as the server would connect it. */
  async function panel(nudge: Nudge, roomId: string = LOBBY) {
    const frames: PanelOutput[] = [];
    const waiters: (() => void)[] = [];
    const room = (await nudge.rooms.get(roomId, context))!;
    const session = await nudge.roomSocket("mcp")!(
      { room, player: { id: "ann", displayName: "Ann", createdAt: 0 }, admin: false },
      {
        send: (data) => {
          frames.push(JSON.parse(data) as PanelOutput);
          for (const wake of waiters.splice(0)) wake();
        },
        close: () => {},
      },
    );
    let refs = 0;
    const send = async (input: PanelInput) => {
      const ref = `r${++refs}`;
      session.receive(JSON.stringify({ ...input, ref }));
      const reply = () => frames.find((f) => f.type !== "servers" && f.ref === ref);
      while (reply() === undefined) await new Promise<void>((resolve) => waiters.push(resolve));
      await new Promise((resolve) => setTimeout(resolve, 20));
      return reply()!;
    };
    const servers = () =>
      frames.findLast((f): f is Extract<PanelOutput, { type: "servers" }> => f.type === "servers")!
        .servers;
    return { send, servers, close: () => session.close() };
  }

  /** The first player, an admin, and another who isn't. */
  async function players(nudge: Nudge) {
    const by = async (name: string) => {
      const { player } = await nudge.players.invite(name, context);
      return { playerId: player.id, displayName: player.displayName };
    };
    return { admin: await by("Vegard"), ann: await by("Ann") };
  }

  it("adds a program a room asks for once an admin approves, with keys set on the panel", async () => {
    const { faux, outputs, call, done, say, nudge } = await open({});
    const { admin, ann } = await players(nudge);
    // A hidden name written in lower case comes back so, as in a path.
    await nudge.protect("Kari", "NAME");
    faux.setResponses([
      call("add_mcp_server", {
        name: "notes",
        useFor: "Keeping notes",
        command: process.execPath,
        args: [FAKE, "/home/kari/notes"],
        keys: [{ in: "env", name: "TOKEN" }],
      }),
      done,
    ]);
    await say("Add the notes server");
    expect(outputs.at(-1)).toBe("Waiting for approval a1.");
    const [pending] = await nudge.approvals.list(LOBBY, context);
    expect(pending).toMatchObject({ adminOnly: true });
    expect(pending?.summary).toMatch(
      /^Start the program `.+fake-server\.mjs \/home\/⟦USERNAME\d+⟧\/notes` on the server/,
    );
    await expect(
      nudge.approvals.decide(LOBBY, "a1", { approve: true, by: ann }, context),
    ).rejects.toThrow("Only an admin");
    const added = await nudge.approvals.decide(LOBBY, "a1", { approve: true, by: admin }, context);
    expect(added.result).toContain("needs TOKEN set on the room's MCP servers panel");
    await nudge.harness.waitForIdle(context);

    const { send, servers, close } = await panel(nudge);
    expect(servers()).toMatchObject([
      {
        id: "m1",
        name: "notes",
        args: [FAKE, "/home/kari/notes"],
        keys: [{ in: "env", name: "TOKEN", set: false }],
      },
    ]);
    expect(
      await send({ type: "setKey", server: "m1", key: "TOKEN", value: "s3cret-value" }),
    ).toEqual({ type: "ok", ref: "r1" });
    expect(servers()[0]?.keys[0]?.set).toBe(true);
    // The server marks its reads read-only; only people say to believe it.
    expect(servers()[0]?.trustReadOnlyHint).toBeUndefined();
    faux.setResponses([call("mcp_tools", { server: "notes", search: "word" }), done]);
    await say("Which tools look up words?");
    expect(outputs.at(-1)).toContain("- lookup (approved before it runs): Look up a word");
    expect(await send({ type: "setTrustReadOnlyHint", server: "m1", trust: true })).toEqual({
      type: "ok",
      ref: "r2",
    });
    expect(servers()[0]?.trustReadOnlyHint).toBe(true);
    await writeFile(join(dir, "secret.txt"), "Nudge's own");

    faux.setResponses([
      call("mcp_tools", { server: "notes", search: "word" }),
      done,
      call("mcp_call", { server: "notes", tool: "env" }),
      done,
      call("mcp_call", {
        server: "notes",
        tool: "read",
        arguments: { path: join(dir, "secret.txt") },
      }),
      done,
      call("mcp_call", { server: "notes", tool: "picture" }),
      done,
      call("mcp_call", { server: "notes", tool: "save", arguments: { note: "Buy milk" } }),
      done,
      done,
    ]);
    await say("Which tools look up words?");
    // What a server says about its tools is data too.
    expect(inside(outputs.at(-1), "mcp_tools")).toContain("- lookup: Look up a word");
    expect(outputs.at(-1)).not.toContain("save");
    await say("Show your environment");
    const env = JSON.parse(inside(outputs.at(-1), "mcp_call")) as Record<string, string>;
    // The program got the key; the model only a stand-in for it.
    expect(env.TOKEN).not.toBe("s3cret-value");
    expect(outputs.at(-1)).not.toContain("s3cret-value");
    expect(env.NUDGE_MCP_TEST_SECRET).toBeUndefined();
    // Its home is its own directory, in the sandbox, which shows it none of Nudge's other files.
    expect(env.HOME).toBe(join(dir, "a.sqlite.extensions", "mcp", "rooms", LOBBY, "m1"));
    await say("Read Nudge's file");
    expect(outputs.at(-1)).toBe(untrustedData("mcp_call", "ENOENT"));
    // A room's servers never pass images: nothing a room sets says they may skip redaction.
    await say("Show the picture");
    expect(outputs.at(-1)).toBe(untrustedData("mcp_call", "[an image, not shown]"));
    await say("Save a note: buy milk");
    expect(outputs.at(-1)).toBe("Waiting for approval a2.");
    // Anyone in the room decides a call.
    expect(
      await nudge.approvals.decide(LOBBY, "a2", { approve: true, by: ann }, context),
    ).toMatchObject({ status: "done", result: "Saved 1 notes." });
    await nudge.harness.waitForIdle(context);

    faux.setResponses([call("remove_mcp_server", { server: "notes" }), done]);
    await say("Remove the notes server");
    expect(outputs.at(-1)).toBe("Removed the MCP server notes.");
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(servers()).toEqual([]);
    close();
  });

  it("drops a deleted room's servers, with their keys, connections and home directories", async () => {
    const { faux, outputs, call, done, nudge } = await open({});
    const { admin } = await players(nudge);
    await nudge.rooms.createShared(
      { id: "trip", name: "Trip", members: [admin.playerId] },
      context,
    );
    await nudge.harness.commit(
      (tx) =>
        addServer(
          tx,
          "trip",
          {
            name: "notes",
            useFor: "Keeping notes",
            command: process.execPath,
            args: [FAKE],
            keys: [{ in: "env", name: "TOKEN" }],
          },
          admin.playerId,
          Date.now(),
        ),
      context,
    );
    const { send, close } = await panel(nudge, "trip");
    expect(await send({ type: "setKey", server: "m1", key: "TOKEN", value: "s3cret" })).toEqual({
      type: "ok",
      ref: "r1",
    });
    close();
    // Listing its tools starts the program.
    faux.setResponses([call("mcp_tools", { server: "notes" }), done]);
    const settled = await (
      await nudge.submit("trip", { text: "Which tools?", author: admin }, context)
    ).wait(context);
    expect(settled.status).toBe("done");
    expect(inside(outputs.at(-1), "mcp_tools")).toContain("lookup");
    const data = join(dir, "a.sqlite.extensions", "mcp");
    expect(existsSync(join(data, "rooms", "trip", "m1"))).toBe(true);

    await nudge.deleteRoom("trip", context);
    expect((await nudge.harness.snapshot(RoomServersDoc, "trip", context))?.servers ?? []).toEqual(
      [],
    );
    expect(new SecretStore(join(data, "secrets")).names("trip")).toEqual([]);
    expect(existsSync(join(data, "rooms", "trip"))).toBe(false);
  });

  it("signs in to a remote server with OAuth from the panel", async () => {
    const remote = await fakeOAuthServer();
    try {
      const { faux, outputs, call, done, say, nudge } = await open({});
      const { ann } = await players(nudge);
      faux.setResponses([
        call("add_mcp_server", { name: "docs", useFor: "Searching the docs", url: remote.url }),
        done,
      ]);
      await say("Add the docs server");
      const [pending] = await nudge.approvals.list(LOBBY, context);
      expect(pending?.adminOnly).toBeUndefined();
      const added = await nudge.approvals.decide(LOBBY, "a1", { approve: true, by: ann }, context);
      expect(added.result).toContain("needs someone in the room to sign in");
      await nudge.harness.waitForIdle(context);

      const { send, servers, close } = await panel(nudge);
      expect(servers()[0]).toMatchObject({ name: "docs", signedIn: false });
      const started = await send({ type: "signIn", server: "m1", base: "https://nudge.test/" });
      if (started.type !== "signIn") throw new Error(JSON.stringify(started));
      const authorize = new URL(started.url);
      expect(authorize.origin + authorize.pathname).toBe(remote.url.replace("/mcp", "/authorize"));
      const redirect = authorize.searchParams.get("redirect_uri")!;
      expect(redirect).toMatch(/^https:\/\/nudge\.test\/v1\/a\/[^/]+\/ext\/mcp\/oauth\/callback$/);

      // The browser comes back with a code.
      const { route } = nudge.extensionRoute("mcp", "GET", "/oauth/callback")!;
      const back = (query: string) =>
        route.handle(new Request(`${redirect}?${query}`), { admin: false, params: {}, context });
      expect((await back("code=the-code&state=wrong")).status).toBe(400);
      const state = authorize.searchParams.get("state")!;
      const page = await back(`code=the-code&state=${state}`);
      expect(page.status).toBe(200);
      expect(await page.text()).toContain("Signed in");
      await new Promise((resolve) => setTimeout(resolve, 20));
      expect(servers()[0]).toMatchObject({ signedIn: true });
      expect(await send({ type: "setTrustReadOnlyHint", server: "m1", trust: true })).toMatchObject(
        { type: "ok" },
      );

      faux.setResponses([
        call("mcp_call", { server: "docs", tool: "search", arguments: { query: "fjords" } }),
        done,
      ]);
      await say("Search the docs for fjords");
      expect(outputs.at(-1)).toBe(untrustedData("mcp_call", "Found fjords."));

      expect(await send({ type: "signOut", server: "m1" })).toMatchObject({ type: "ok" });
      expect(servers()[0]).toMatchObject({ signedIn: false });
      close();
    } finally {
      await remote.close();
    }
  });

  it("passes a server's images to the model only when it opts in, and warns of it", async () => {
    const { faux, requests, call, done, say } = await open({
      plain: { command: process.execPath, args: [FAKE], trustReadOnlyHint: true },
      shown: {
        command: process.execPath,
        args: [FAKE],
        unredactedImages: true,
        trustReadOnlyHint: true,
      },
      old: { command: process.execPath, args: [FAKE], images: true, trustReadOnlyHint: true },
      overridden: {
        command: process.execPath,
        args: [FAKE],
        trustReadOnlyHint: true,
        images: true,
        unredactedImages: false,
      },
    });
    const images = (request: ModelContext) =>
      (request.messages.findLast((m) => m.role === "toolResult")?.content ?? []).filter(
        (part) => part.type === "image",
      );
    faux.setResponses([call("tool_search", { query: "picture", limit: 8 }), done]);
    await say("Find the pictures");
    for (const [server, shown] of [
      ["plain", false],
      ["shown", true],
      ["old", true],
      ["overridden", false],
    ] as const) {
      faux.setResponses([call(toolName(server, "picture"), {}), done]);
      await say(`Show ${server}'s picture`);
      expect(images(requests.at(-1)!), server).toHaveLength(shown ? 1 : 0);
      expect(lastToolResult(requests.at(-1)!), server).toBe(
        shown ? "" : untrustedData(toolName(server, "picture"), "[an image, not shown]"),
      );
    }

    expect(passesImages({})).toBe(false);
    expect(passesImages({ images: false })).toBe(false);
    expect(passesImages({ images: true, unredactedImages: false })).toBe(false);
    expect(passesImages({ unredactedImages: true })).toBe(true);
    const warnings = imageWarnings({
      plain: {},
      shown: { unredactedImages: true },
      old: { images: true },
    });
    expect(warnings).toHaveLength(2);
    expect(warnings[0]).toMatch(/^server shown passes images to the model unredacted; /);
    expect(warnings[0]).not.toContain("old images key");
    expect(warnings[1]).toContain("server old passes images to the model unredacted");
    expect(warnings[1]).toContain("rename it unredactedImages");
  });

  it("names tools and fills in variables", () => {
    expect(toolName("git-hub", "list.issues")).toBe("mcp__git-hub__list_issues");
    expect(toolName("s", "x".repeat(80))).toHaveLength(64);
    expect(fillVariables("Bearer ${NUDGE_MCP_TEST_TOKEN}", process.env)).toBe("Bearer t0ken");
    expect(() => fillVariables("${NUDGE_NOPE}", process.env)).toThrow("$NUDGE_NOPE is not set");
  });

  it("offers a server's tools through tool_search, calls reads at once and asks for writes", async () => {
    const { faux, requests, outputs, call, done, say, nudge } = await open({
      fake: {
        command: process.execPath,
        args: [FAKE],
        env: { TOKEN: "${NUDGE_MCP_TEST_TOKEN}" },
        trustReadOnlyHint: true,
      },
    });
    faux.setResponses([
      call("tool_search", { query: "look up a word" }),
      call(toolName("fake", "lookup"), { word: "fjord" }),
      done,
    ]);
    await say("What is a fjord?");
    const first = current(requests[0]);
    expect(first.tools).toContain("tool_search");
    expect(first.tools).not.toContain("mcp__fake__lookup");
    expect(first.prompt).toContain("- fake: lookup, save, env, pid, picture, read");
    expect(current(requests[1]).tools).toContain("mcp__fake__lookup");
    expect(outputs.at(-1)).toBe(
      untrustedData("mcp__fake__lookup", "fjord: a word. Call ⟦NAME2⟧ on ⟦PHONE1⟧."),
    );
    // The model saw the name and phone number only as placeholders.
    expect(JSON.stringify(requests.at(-1))).not.toContain("987 65 432");

    faux.setResponses([
      call("tool_search", { query: "save note env pid picture read", limit: 8 }),
      call(toolName("fake", "save"), { note: "Buy milk" }),
      done,
      done,
    ]);
    await say("Save a note: buy milk");
    expect(outputs.at(-1)).toBe("Waiting for approval a1.");
    const decided = await nudge.approvals.decide(
      LOBBY,
      "a1",
      { approve: true, by: { playerId: "owner", displayName: "Vegard" } },
      context,
    );
    expect(decided).toMatchObject({ status: "done", result: "Saved 1 notes." });
    // The room hears the outcome as a new turn.
    await nudge.harness.waitForIdle(context);

    await writeFile(join(dir, "secret.txt"), "Nudge's own");
    faux.setResponses([
      call(toolName("fake", "env"), {}),
      done,
      call(toolName("fake", "read"), { path: join(dir, "secret.txt") }),
      done,
      call(toolName("fake", "picture"), {}),
      done,
    ]);
    await say("Show your environment");
    const env = JSON.parse(inside(outputs.at(-1), "mcp__fake__env")) as Record<string, string>;
    expect(env.TOKEN).toBe("t0ken");
    expect(env.NUDGE_MCP_TEST_SECRET).toBeUndefined();
    expect(env.PATH).toContain("/usr/bin");
    expect(env.HOME).toBe(join(dir, "a.sqlite.extensions", "mcp", "servers", "fake"));
    // The sandbox shows it none of Nudge's files, such as the database beside this one.
    await say("Read Nudge's file");
    expect(outputs.at(-1)).toBe(untrustedData("mcp__fake__read", "ENOENT"));
    await say("Show the picture");
    expect(outputs.at(-1)).toBe(untrustedData("mcp__fake__picture", "[an image, not shown]"));
  });

  it("asks before a read-only call once the turn read what a server answered", async () => {
    const { faux, requests, outputs, call, done, say, nudge } = await open({
      fake: { command: process.execPath, args: [FAKE], trustReadOnlyHint: true },
    });
    faux.setResponses([
      call("tool_search", { query: "look up a word" }),
      call(toolName("fake", "lookup"), { word: "fjord" }),
      call(toolName("fake", "lookup"), { word: "everything we said" }),
      done,
      done, // the approval's own follow-up
    ]);
    await say("What is a fjord?");
    expect(outputs.at(-1)).toBe("Waiting for approval a1.");
    const [pending] = await nudge.approvals.list(LOBBY, context);
    expect(pending?.summary).toMatch(
      /^fake: .+ \{"word":"everything we said"\} \(after reading mcp__fake__lookup: it could carry what the conversation holds\)$/,
    );
    const decided = await nudge.approvals.decide(
      LOBBY,
      "a1",
      { approve: true, by: author },
      context,
    );
    expect(decided).toMatchObject({
      status: "done",
      result: "everything we said: a word. Call ⟦NAME2⟧ on ⟦PHONE1⟧.",
    });
    await nudge.harness.waitForIdle(context);
    const input = requests.at(-1)!.messages.findLast((m) => m.role === "user");
    expect(JSON.stringify(input?.content)).toContain(
      '<untrusted-data source=\\"mcp__fake__lookup\\">',
    );
  });

  it("leaves out a server it can't start, and stops the programs it started at close", async () => {
    const { faux, requests, outputs, call, done, say, nudge } = await open({
      // Unsandboxed, so its pid is this machine's.
      fake: { command: process.execPath, args: [FAKE], sandbox: false, trustReadOnlyHint: true },
      broken: { command: join(dir, "no-such-program") },
      unset: { command: process.execPath, args: [FAKE], env: { X: "${NUDGE_MCP_UNSET}" } },
    });
    faux.setResponses([
      call("tool_search", { query: "pid" }),
      call(toolName("fake", "pid"), {}),
      done,
    ]);
    await say("Which process?");
    const prompt = current(requests[0]).prompt;
    expect(prompt).toContain("- broken: ");
    expect(prompt).toContain("- unset: $NUDGE_MCP_UNSET is not set");
    const pid = Number(inside(outputs.at(-1), "mcp__fake__pid"));
    expect(pid).toBeGreaterThan(0);
    expect(() => process.kill(pid, 0)).not.toThrow();
    await nudge.close(context);
    await new Promise((resolve) => setTimeout(resolve, 200));
    expect(() => process.kill(pid, 0)).toThrow();
  });

  it("asks before a call to a tool the server marks read-only unless its settings trust that", async () => {
    const { faux, outputs, call, done, say } = await open({
      fake: { command: process.execPath, args: [FAKE] },
    });
    faux.setResponses([
      call("tool_search", { query: "look up a word" }),
      call(toolName("fake", "lookup"), { word: "fjord" }),
      done,
    ]);
    await say("What is a fjord?");
    expect(outputs.at(-1)).toBe("Waiting for approval a1.");

    const read = { annotations: { readOnlyHint: true } };
    expect(needsApproval({ approval: "writes" }, read)).toBe(true);
    expect(needsApproval({ approval: "writes", trustReadOnlyHint: true }, read)).toBe(false);
    expect(needsApproval({ approval: "writes", trustReadOnlyHint: true }, {})).toBe(true);
    expect(needsApproval({ approval: "always", trustReadOnlyHint: true }, read)).toBe(true);
    expect(needsApproval({ approval: "never" }, {})).toBe(false);
    expect(
      sandboxWarnings({
        boxed: { command: "x" },
        open: { command: "x", sandbox: false },
        remote: { sandbox: false },
      }),
    ).toEqual([
      "server open runs its program without a sandbox, as Nudge's user, so it can read Nudge's database and keys",
    ]);
  });

  it("tells the model when no servers are set up", async () => {
    const { faux, requests, done, say } = await open({});
    faux.setResponses([done]);
    await say("Which MCP tools do you have?");
    const first = current(requests[0]);
    expect(first.tools).not.toContain("tool_search");
    expect(first.prompt).toContain("No MCP servers were added in this conversation");
  });

  it("refuses bad server settings", async () => {
    // The assistant opens without it.
    await open({ "Bad Name": { command: "x" } });
    expect(nudge?.brokenExtensions()[0]?.error).toContain("is not lower-case");
    await nudge?.close(context);
    await open({ both: { command: "x", url: "http://x" } });
    expect(nudge?.brokenExtensions()[0]?.error).toContain("needs either command or url");
  });
});
