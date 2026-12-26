// Task eval: does the assistant still do its job with private data hidden, and what does the
// provider get? Runs each task through the whole assistant with made-up tools, once per privacy
// setting, and compares. Nobody in the tasks is real.
// pnpm -C packages/core eval:tasks -- [--model anthropic/claude-haiku-5-5]
//   [--privacy none,old,default,deep] [--tasks age,phone] [--runs 3] [--parallel 6]
//   [--local http://127.0.0.1:8080/v1] [--models-dir server/models]
// Keys come from the environment only (ANTHROPIC_API_KEY, …). `--local` uses an OpenAI-compatible
// server instead, such as llama-server. Needs `pnpm -C packages/core build`.
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { parseArgs } from "node:util";
import {
  BACKGROUND_CONTEXT,
  buildModels,
  createNudge,
  criticalDetectors,
  defineNudgeExtension,
  defineTool,
  LOBBY,
  startLocalModel,
  Type,
} from "../../dist/index.js";
import type { PrivacyOptions } from "../../dist/index.js";
import {
  ANSWERS,
  type Call,
  HOUSEHOLD,
  PLAYERS,
  PRIVATE,
  PUBLIC_TOOLS,
  type Task,
  tasks,
  TOOLS,
} from "./tasks.ts";

const argv = process.argv.slice(2);
const { values } = parseArgs({
  // pnpm passes the `--` separator through to the script
  args: argv[0] === "--" ? argv.slice(1) : argv,
  options: {
    model: { type: "string", default: "anthropic/claude-haiku-5-5" },
    local: { type: "string" },
    privacy: { type: "string", default: "none,old,default" },
    tasks: { type: "string" },
    runs: { type: "string", default: "3" },
    parallel: { type: "string", default: "6" },
    timeout: { type: "string", default: "90" },
    "models-dir": { type: "string" },
    out: { type: "string", default: join(import.meta.dirname, ".eval") },
  },
});
const fail = (message: string): never => {
  console.error(message);
  process.exit(1);
};

const [provider, ...rest] = values.local ? ["local", "local"] : values.model!.split("/");
const modelId = rest.join("/");
const models = buildModels(
  values.local
    ? [
        {
          id: "local",
          baseUrl: values.local,
          models: [{ id: "local", contextWindow: 16_384, maxTokens: 512 }],
        },
      ]
    : [],
);
const model = models.getModel(provider!, modelId) ?? fail(`Unknown model ${values.model}.`);
if ((await models.checkAuth(provider!).catch(() => undefined)) === undefined)
  fail(`No credentials for ${provider}. Set its API key in the environment.`);

/**
 * What the assistant hides. "none" is how well the model does with everything readable, "old" is
 * ADR 15's default, "default" ADR 32's, "deep" that with the local model.
 */
const SETTINGS: Record<string, () => PrivacyOptions> = {
  none: () => ({ detectors: [] }),
  old: () => ({ detectors: criticalDetectors }),
  default: () => ({}),
  deep: () => ({ deep, deepMode: "required" }),
};
const settings = values.privacy!.split(",");
for (const name of settings) if (!SETTINGS[name]) fail(`Unknown privacy setting ${name}.`);
const deep = settings.includes("deep")
  ? startLocalModel(values["models-dir"] ?? fail("deep needs --models-dir."))
  : undefined;
const wanted = values.tasks?.split(",");
const selected = tasks.filter((task) => wanted?.includes(task.id) ?? true);
if (selected.length === 0) fail(`No tasks match ${values.tasks}.`);

type Result = {
  setting: string;
  task: string;
  needs: Task["needs"];
  passed: boolean;
  /** Set when the run failed or took too long, which says nothing about privacy. */
  error?: string;
  /** The answer shows a placeholder, or talks about hidden values. */
  odd: boolean;
  direct: string[];
  indirect: string[];
  /** Where each value was, with the text around it. */
  where: string[];
  answer: string;
  calls: Call[];
  tokens: { input: number; output: number };
  usd: number;
};

/** Leaves out of a request what is no text the model reads, where a token count may be "1958". */
const readable = (key: string, value: unknown) =>
  ["usage", "timestamp", "thinkingSignature", "textSignature", "id", "toolCallId"].includes(key)
    ? undefined
    : value;

/** The values of `list` in a request, as whole words, whatever their case. */
function sent(requests: string, list: readonly string[]): string[] {
  return list.filter((value) =>
    new RegExp(
      `(?<![\\p{L}\\d])${value.replace(/[.]/g, "\\.").replace(/ /g, "\\s*")}(?![\\p{L}\\d])`,
      "iu",
    ).test(requests),
  );
}

async function run(task: Task, setting: string): Promise<Result> {
  const calls: Call[] = [];
  const requests: string[] = [];
  const household = defineNudgeExtension({
    name: "household",
    version: "1",
    setup: () => ({
      tools: Object.entries(TOOLS).map(([name, [description, args]]) =>
        defineTool({
          name,
          description,
          parameters: Type.Object(Object.fromEntries(args.map((arg) => [arg, Type.String()]))),
          execute: async (input) => {
            const given = input as Record<string, string>;
            calls.push({ tool: name, args: given });
            return { output: [{ type: "text", text: ANSWERS[name]!(given) }] };
          },
        }),
      ),
      publicTools: PUBLIC_TOOLS,
    }),
  });
  const started = Date.now();
  // Boxing Day 2026, 13:00 in Oslo: the tasks' dates follow from it.
  const now = () => Date.parse("2026-12-26T12:00:00Z") + (Date.now() - started);
  const nudge = await createNudge(
    {
      database: ":memory:",
      models,
      model: { provider: provider!, modelId },
      timeZone: "Europe/Oslo",
      instructions: HOUSEHOLD,
      extensions: [{ extension: household }],
      now,
      privacy: {
        ...SETTINGS[setting]!(),
        onRequest: ({ context }) => void requests.push(JSON.stringify(context.messages, readable)),
      },
    },
    BACKGROUND_CONTEXT,
  );
  const result: Result = {
    setting,
    task: task.id,
    needs: task.needs,
    passed: false,
    odd: false,
    direct: [],
    indirect: [],
    where: [],
    answer: "",
    calls,
    tokens: { input: 0, output: 0 },
    usd: 0,
  };
  try {
    const players = [];
    for (const name of PLAYERS)
      players.push((await nudge.players.invite(name, BACKGROUND_CONTEXT)).player);
    // Players' names are hidden whatever the detectors are; those settings had them readable.
    if (setting === "none" || setting === "old")
      for (const name of PLAYERS) await nudge.release(name);
    const [vilde] = players;
    const author = { playerId: vilde!.id, displayName: vilde!.displayName };
    for (const text of task.say) {
      const submission = await nudge.submit(LOBBY, { text, author }, BACKGROUND_CONTEXT);
      let timer: NodeJS.Timeout | undefined;
      await Promise.race([
        submission.wait(BACKGROUND_CONTEXT),
        new Promise((_, reject) => {
          timer = setTimeout(() => reject(new Error("timed out")), Number(values.timeout) * 1000);
        }),
      ]).finally(() => clearTimeout(timer));
    }
    await nudge.harness.waitForIdle(BACKGROUND_CONTEXT);
    const conversation = await nudge.conversation(LOBBY, BACKGROUND_CONTEXT);
    const { messages } = await conversation.context(BACKGROUND_CONTEXT);
    // Only what the person reads: not the thinking, nor the tool calls.
    const said = messages
      .slice(messages.findLastIndex((m) => m.role === "user") + 1)
      .flatMap((m) => (m.role === "assistant" ? m.content : []))
      .flatMap((block) => (block.type === "text" ? [block.text] : []));
    result.answer = nudge.showTo(vilde!.id, said.join("\n")).trim();
    result.passed = task.check({ calls, answer: result.answer });
    result.odd = /⟦|⟧|placeholder|plassholder|\bredacted\b|\banonymi[sz]ed\b/i.test(result.answer);
    if (requests.length === 0) result.error = "no request was sent";
  } catch (error) {
    result.error = String(error);
  } finally {
    await nudge.close(BACKGROUND_CONTEXT).catch(() => {});
  }
  const all = requests.join("\n");
  result.direct = sent(all, PRIVATE.direct);
  result.indirect = sent(all, PRIVATE.indirect);
  if (setting !== "none" && setting !== "old")
    result.where = [...result.direct, ...result.indirect].map((value) => {
      const at = all.toLowerCase().indexOf(value.toLowerCase());
      return `${value}: ${all.slice(Math.max(0, at - 80), at + 80)}`;
    });
  // About 3.5 characters a token; without caching, so an upper bound on the cost.
  result.tokens.input = Math.round(requests.reduce((sum, r) => sum + r.length, 0) / 3.5);
  result.usd = (result.tokens.input * model.cost.input) / 1e6;
  return result;
}

const queue = Array.from({ length: Number(values.runs) }, () =>
  selected.flatMap((task) => settings.map((setting) => ({ task, setting }))),
).flat();
const results: Result[] = [];
const total = queue.length;
await Promise.all(
  Array.from({ length: Number(values.parallel) }, async () => {
    for (let job = queue.shift(); job !== undefined; job = queue.shift())
      results.push(await run(job.task, job.setting));
  }),
);
await deep?.close?.();

const of = (setting: string, needs?: Task["needs"]) =>
  results.filter((r) => r.setting === setting && (needs === undefined || r.needs === needs));
const passed = (rows: Result[]) => `${rows.filter((r) => r.passed).length}/${rows.length}`;
const union = (rows: Result[], key: "direct" | "indirect") =>
  new Set(rows.flatMap((r) => r[key])).size;
const table = [
  "| setting | tasks done | needs nothing | pass on | tell apart | needs content | odd answers | errors | direct values sent | indirect values sent |",
  "|---|---|---|---|---|---|---|---|---|---|",
  ...settings.map((s) => {
    const rows = of(s);
    const kinds = (["nothing", "pass", "tell-apart", "content"] as const).map((n) =>
      passed(of(s, n)),
    );
    return `| ${[s, passed(rows), ...kinds, rows.filter((r) => r.odd).length, rows.filter((r) => r.error).length, `${union(rows, "direct")}/${PRIVATE.direct.length}`, `${union(rows, "indirect")}/${PRIVATE.indirect.length}`].join(" | ")} |`;
  }),
  "",
  `| task | needs | ${settings.join(" | ")} |`,
  `|---|---|${settings.map(() => "---").join("|")}|`,
  ...selected.map(
    (task) =>
      `| ${task.id} | ${task.needs} | ${settings
        .map((s) => passed(of(s).filter((r) => r.task === task.id)))
        .join(" | ")} |`,
  ),
].join("\n");
console.log(`${values.local ? "local model" : values.model}: ${total} runs\n\n${table}`);
for (const s of settings) {
  const rows = of(s);
  const list = (key: "direct" | "indirect") => [...new Set(rows.flatMap((r) => r[key]))].join(", ");
  console.log(`\n${s} sent: ${list("direct") || "–"} | ${list("indirect") || "–"}`);
}
const input = results.reduce((sum, r) => sum + r.tokens.input, 0);
console.log(`\nAbout ${Math.round(input / 1000)}k input tokens.`);
mkdirSync(values.out!, { recursive: true });
const file = join(values.out!, `results-${new Date().toISOString().replace(/[:.]/g, "-")}`);
writeFileSync(`${file}.json`, JSON.stringify(results, null, 1));
writeFileSync(`${file}.md`, `${table}\n`);
console.log(`Results: ${file}.json`);
process.exit(0);
