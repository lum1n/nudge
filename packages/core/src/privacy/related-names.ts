import type { Message } from "@earendil-works/pi-ai";
import { PLACEHOLDER, type Vault } from "./vault.ts";

/** Whole names listed for one short name at most, so an address book doesn't fill the request. */
const MAX_WHOLE = 5;

/**
 * Says which first and family names belong to which whole names. "Torunn" and "Torunn Myhre" are
 * two placeholders, so the model couldn't tell that they may be the same person. Each pair is
 * told once, in the first user message or tool result by which both have been in the request: a
 * message's note depends only on what comes before it, so prompt caches stay valid, and it only
 * tells of names the conversation has. The messages are redacted already.
 */
export function noteRelatedNames(messages: readonly Message[], vault: Vault): Message[] {
  const short = new Map<string, string>();
  const whole = new Map<string, readonly string[]>();
  const told = new Set<string>();
  return messages.map((message) => {
    for (const placeholder of namesIn(message)) {
      if (short.has(placeholder) || whole.has(placeholder)) continue;
      const value = vault.get(placeholder)?.value;
      if (value === undefined) continue;
      const words = value.toLowerCase().trim().split(/\s+/u);
      if (words.length === 1) short.set(placeholder, words[0]!);
      else whole.set(placeholder, words);
    }
    if (message.role !== "user" && message.role !== "toolResult") return message;
    const facts: string[] = [];
    for (const [part, word] of short)
      for (const [which, at] of [
        ["first", 0],
        ["family", -1],
      ] as const) {
        const all = [...whole].filter(([, words]) => words.at(at) === word).map(([name]) => name);
        const key = `${part} ${which} `;
        const fresh = all.filter((name) => !told.has(key + name));
        if (fresh.length === 0 || all.length > MAX_WHOLE) continue;
        for (const name of fresh) told.add(key + name);
        // All of them again when one is new: a first name two people share is no longer clear.
        facts.push(`${part} is the ${which} name of ${all.join(" and of ")}`);
      }
    return facts.length === 0 ? message : withNote(message, `[Names: ${facts.join("; ")}]`);
  });
}

function namesIn(message: Message): Set<string> {
  const found = new Set<string>();
  const visit = (value: unknown): void => {
    if (typeof value === "string") {
      if (value.includes("⟦NAME"))
        for (const [placeholder, kind] of value.matchAll(PLACEHOLDER))
          if (kind === "NAME") found.add(placeholder);
    } else if (Array.isArray(value)) value.forEach(visit);
    else if (value !== null && typeof value === "object" && !("mimeType" in value))
      Object.values(value).forEach(visit);
  };
  visit(message.content);
  if (message.role === "system") visit(message.sections);
  return found;
}

function withNote<T extends Extract<Message, { role: "user" | "toolResult" }>>(
  message: T,
  note: string,
): T {
  return {
    ...message,
    content:
      typeof message.content === "string"
        ? `${message.content}\n${note}`
        : [...message.content, { type: "text", text: note }],
  };
}
