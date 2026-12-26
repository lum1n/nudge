import type { Context, Message } from "@earendil-works/pi-ai";
import { describe, expect, it } from "vitest";
import { builtinDetectors } from "../src/privacy/detectors.ts";
import { redactContext } from "../src/privacy/redact.ts";
import { Vault } from "../src/privacy/vault.ts";

const user = (content: string): Message => ({ role: "user", content, timestamp: 0 });
const redacted = (messages: Message[], vault = new Vault()) =>
  redactContext({ messages } as Context, vault, builtinDetectors).messages.map((m) => m.content);

describe("names that belong together", () => {
  it("are told once, by the message where both have shown up", () => {
    const all = redacted([
      user("My mother is Torunn Myhre."),
      user("What is Torunn to Emma?"),
      user("Mail Torunn."),
    ]);
    expect(all).toEqual([
      "My mother is ⟦NAME1⟧.",
      "What is ⟦NAME2⟧ to ⟦NAME3⟧?\n[Names: ⟦NAME2⟧ is the first name of ⟦NAME1⟧]",
      "Mail ⟦NAME2⟧.",
    ]);
  });

  it("are told again when a first name turns out to be two people's", () => {
    const all = redacted([
      user("Ring Kari Solheim. Kari er hjemme."),
      user("Kari Nordby også."),
    ]) as string[];
    expect(all[0]).toMatch(/\[Names: ⟦NAME(\d)⟧ is the first name of ⟦NAME\d⟧\]$/);
    expect(all[1]).toMatch(/is the first name of ⟦NAME\d⟧ and of ⟦NAME\d⟧\]$/);
  });

  it("change nothing before the message that brings them, so prompt caches stay valid", () => {
    const vault = new Vault();
    const first = [user("Torunn Myhre fyller år."), user("Hva med Emma?")];
    const before = redacted(first, vault);
    expect(redacted([...first, user("Ring Torunn")], vault).slice(0, 2)).toEqual(before);
  });

  it("are only the conversation's own", () => {
    const vault = new Vault();
    redacted([user("Torunn Myhre bor her.")], vault);
    expect(redacted([user("Ring Torunn")], vault)[0]).not.toContain("[Names");
  });

  it("are told of a family name too, and in a tool result, after what it holds", () => {
    const result: Message = {
      role: "toolResult",
      toolCallId: "1",
      toolName: "lookup",
      content: [{ type: "text", text: "Torunn Myhre" }],
      isError: false,
      timestamp: 0,
    };
    const vault = new Vault();
    vault.protect("Myhre", "NAME");
    expect(redacted([user("Hvem er Myhre?"), result], vault)).toEqual([
      "Hvem er ⟦NAME1⟧?",
      [
        { type: "text", text: "⟦NAME2⟧" },
        { type: "text", text: "[Names: ⟦NAME1⟧ is the family name of ⟦NAME2⟧]" },
      ],
    ]);
  });

  it("wait for the next user message when the assistant brings them together", () => {
    const vault = new Vault();
    const answer = {
      role: "assistant",
      content: [{ type: "text", text: "Ring Torunn" }],
    } as unknown as Message;
    const all = redacted([user("Torunn Myhre bor her."), answer, user("Takk")], vault);
    expect(JSON.stringify(all.slice(0, 2))).not.toContain("[Names");
    expect(all[2]).toBe("Takk\n[Names: ⟦NAME2⟧ is the first name of ⟦NAME1⟧]");
  });

  it("are left out when more than five people share the name", () => {
    const people = ["Berg", "Dahl", "Hagen", "Lund", "Moen", "Strand"].map(
      (name) => `Kari ${name}`,
    );
    const note = (names: string[]) => redacted([user(`${names.join(", ")}. Ring Kari.`)])[0];
    expect(note(people.slice(0, 5))).toContain("[Names");
    expect(note(people)).not.toContain("[Names");
  });
});
