import { Type } from "@earendil-works/pi-ai";
import { defineTool, type ToolRegistration } from "@earendil-works/pi-durable";
import { readsOnly } from "../extensions/reads.ts";

export type HiddenToolOptions = {
  readonly timeZone: string;
  readonly now: () => number;
  /** Hides a result that says what a hidden value does, only where the tool gives it. */
  readonly hide: (value: string, kind: "AGE" | "YEAR") => string;
  /** The placeholder of a value that has one, else the value. */
  readonly placeholder: (value: string) => string;
};

type Day = { readonly year: number; readonly month: number; readonly day: number };

/**
 * What the model can't do with values it doesn't see (ADR 32): work out an age from a birth year,
 * and sort names. The tools get the values, and what they answer is hidden again.
 */
export function createHiddenTools(options: HiddenToolOptions): ToolRegistration[] {
  const text = (value: string, isError = false) => ({
    output: [{ type: "text" as const, text: value }],
    ...(isError ? { isError } : {}),
  });

  const age = defineTool({
    name: "age",
    description:
      "Work out how old someone is or turns, from a birth date whose year is a placeholder. Use it " +
      "for every question about their age; never calculate with the placeholder yourself. The age " +
      "comes back as a placeholder people see the number of. You don't know it, so to compare it " +
      "with a limit, such as whether they are old enough, give `at_least`.",
    parameters: Type.Object({
      born: Type.String({
        description: "The birth date as YYYY-MM-DD, with the placeholder in place of the year.",
      }),
      on: Type.Optional(
        Type.String({ description: "The date to give the age on, YYYY-MM-DD. Default today." }),
      ),
      turns: Type.Optional(
        Type.Integer({ description: "Instead: give the year they turn this age.", minimum: 1 }),
      ),
      at_least: Type.Optional(
        Type.Integer({
          description: "Also: say whether they are at least this old then.",
          minimum: 1,
        }),
      ),
    }),
    execute: async ({ born, on, turns, at_least: limit }) => {
      const today = dayIn(options.now(), options.timeZone);
      const birth = parseDay(born, today.year);
      if (birth === undefined)
        return text("Give the birth date as YYYY-MM-DD, with its placeholder as the year.", true);
      if (turns !== undefined)
        return text(`Turns ${turns} in ${options.hide(String(birth.year + turns), "YEAR")}.`);
      const at = on === undefined ? today : parseDay(on, today.year);
      if (at === undefined) return text("Give `on` as YYYY-MM-DD.", true);
      const before = at.month < birth.month || (at.month === birth.month && at.day < birth.day);
      const years = at.year - birth.year - (before ? 1 : 0);
      if (years < 0) return text("That is before the birth date.", true);
      const date = [at.year, pad(at.month), pad(at.day)].join("-");
      const known =
        limit === undefined
          ? "You don't see the number: to compare it with a limit, call again with at_least."
          : `That is ${years >= limit ? `${limit} or older` : `younger than ${limit}`}.`;
      return text(`${options.hide(String(years), "AGE")} years old on ${date}. ${known}`);
    },
  });

  const sort = defineTool({
    name: "sort_names",
    description:
      "Sort names, or other values that are placeholders, alphabetically. You can't tell their order yourself.",
    parameters: Type.Object({ names: Type.Array(Type.String(), { minItems: 2, maxItems: 500 }) }),
    execute: async ({ names }) => {
      const collator = new Intl.Collator("nb", { numeric: true });
      return text([...names].sort(collator.compare).map(options.placeholder).join("\n"));
    },
  });

  return [readsOnly(age), readsOnly(sort)];
}

const MONTHS =
  "jan feb mar apr mai jun jul aug sep okt nov des january february march april may june july august september october november december januar februar mars juni juli oktober desember".split(
    " ",
  );
const monthOf = (name: string) => {
  const lower = name.toLowerCase();
  if (!MONTHS.some((month) => month === lower)) return undefined;
  const at = "jan feb mar apr ma jun jul aug sep o nov de".split(" ");
  return at.findIndex((start) => lower.startsWith(start)) + 1;
};

/** A date as `2017-06-14`, `14.06.2017`, `14 June 2017` or `14. juni 2017`; the year may have two digits. */
function parseDay(text: string, thisYear: number): Day | undefined {
  const iso = /^\s*(\d{4}|\d{2})-(\d{1,2})-(\d{1,2})(?!\d)/u.exec(text);
  const numbers = /^\s*(\d{1,2})[./](\d{1,2})[./](\d{4}|\d{2})\s*$/u.exec(text);
  const words = /^\s*(\d{1,2})\.?\s+(\p{L}+)\.?,?\s+(\d{4}|\d{2})\s*$/u.exec(text);
  const [year, month, day] = iso
    ? [iso[1]!, Number(iso[2]), Number(iso[3])]
    : numbers
      ? [numbers[3]!, Number(numbers[2]), Number(numbers[1])]
      : words
        ? [words[3]!, monthOf(words[2]!), Number(words[1])]
        : [];
  if (year === undefined || month === undefined || day === undefined) return undefined;
  if (month < 1 || month > 12 || day < 1 || day > 31) return undefined;
  const short = Number(year);
  const full = year.length === 4 ? short : short + (short > thisYear % 100 ? 1900 : 2000);
  return { year: full, month, day };
}

const pad = (n: number) => String(n).padStart(2, "0");

function dayIn(now: number, timeZone: string): Day {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(now);
  const [year, month, day] = parts.split("-").map(Number);
  return { year: year!, month: month!, day: day! };
}
