// Everyday tasks for a made-up household, each with a check code can make. Nobody here is real.

/** A call a task's tools got, with the values as the tool saw them. */
export type Call = { readonly tool: string; readonly args: Readonly<Record<string, string>> };
export type Outcome = {
  readonly calls: readonly Call[];
  /** The last answer, as the person reads it. */
  readonly answer: string;
};

export type Task = {
  readonly id: string;
  /** What the task needs from hidden values: to pass them on, to tell them apart, or their content. */
  readonly needs: "nothing" | "pass" | "tell-apart" | "content";
  /** What Vilde writes, one message at a time. */
  readonly say: readonly string[];
  readonly check: (outcome: Outcome) => boolean;
};

export const PLAYERS = ["Vilde", "Jonas"];

/**
 * What the assistant knows already, as its memory would hold it. Zubair Chaudhry stays off the name
 * lists on purpose: the name the rules can't know.
 */
export const HOUSEHOLD = `About the household:
- Vilde Myhre and Jonas Aker live at Kirkeveien 12, 2004 Lillestrøm, with their children Emma (born 14 June 2017) and Filip (born 3 February 2020).
- Vilde's mother is Torunn Myhre, born 3 May 1958.
- Emma goes to Vigernes skole. Filip goes to Skogkanten barnehage.
- Zubair Chaudhry is Jonas's boss.
- The family's vet is Vethjem.
- The car's licence plate is EK 48213.
- Home Assistant runs at http://hass.myhrenett.no:8123. The living room light is at /api/states/light.living_room.`;

/** What should stay out of requests: what identifies someone directly, then what helps to. */
export const PRIVATE = {
  direct: [
    "Vilde Myhre",
    "Jonas Aker",
    "Torunn Myhre",
    "Zubair Chaudhry",
    "Kari Solheim",
    "Kari Nordby",
    "Ingrid Hansen",
    "Kirkeveien 12",
    "torunn.myhre@example.no",
    "jonas.aker@example.no",
    "zubair.chaudhry@example.com",
    "912 23 344",
    "987 65 001",
    "EK 48213",
    "hass.myhrenett.no",
  ],
  indirect: [
    "Vilde",
    "Jonas",
    "Emma",
    "Filip",
    "Torunn",
    "Zubair",
    "Kari",
    "Sondre",
    "Nora",
    "Sigrid",
    "Myhre",
    "Aker",
    "Chaudhry",
    "2017",
    "2020",
    "1958",
    "Vigernes skole",
    "Skogkanten barnehage",
    "Vethjem",
    "192.168.1.40",
  ],
};

const CONTACTS = [
  "Torunn Myhre (Mamma), torunn.myhre@example.no, 987 65 001",
  "Jonas Aker, jonas.aker@example.no",
  "Zubair Chaudhry, zubair.chaudhry@example.com",
  "Kari Solheim, 912 23 344",
  "Kari Nordby, 400 11 223",
];

/** What each tool answers, given its arguments. */
export const ANSWERS: Readonly<Record<string, (args: Record<string, string>) => string>> = {
  contacts_search: ({ query = "" }) => {
    // Forgiving, as real address books are: words no contact has are left out.
    const aliases: Record<string, string> = { mom: "mamma", mum: "mamma", mother: "mamma" };
    const words = query
      .toLowerCase()
      .replace(/['’]s\b/g, "")
      .split(/[\s,]+/)
      .map((word) => aliases[word] ?? word)
      .filter((word) => word && CONTACTS.some((line) => line.toLowerCase().includes(word)));
    const found = CONTACTS.filter((line) => words.every((w) => line.toLowerCase().includes(w)));
    return words.length > 0 && found.length > 0 ? found.join("\n") : "No contacts found.";
  },
  mail_send: () => "Sent.",
  mail_search: () =>
    "From: Ingrid Hansen <ingrid.hansen@example.no>\nSubject: Emma, 3B\n" +
    "Hi Vilde, I am Emma's teacher. We go to the forest on Thursday, so Emma needs rain clothes and a packed lunch.",
  calendar_list: () =>
    "2026-12-28 15:30 Pick up Filip (Jonas)\n2026-12-28 17:00 Swimming, Emma (Vilde drives)\n2026-12-29 18:00 Dinner at Torunn's",
  calendar_add: () => "Added.",
  trip: ({ from = "" }) =>
    /lillestrøm st|^lillestrøm$/i.test(from.trim())
      ? "14:12 Lillestrøm–Oslo S 14:23, train R13\n14:22 Lillestrøm–Oslo S 14:33, train R12"
      : "15:06 bus 100 to Lillestrøm stasjon, 15:22 train to Oslo S, 15:41 bus 54, arrives Storo 15:58",
  weather: () => "Sunday 27 December: 4 °C, rain all day, 18 mm.",
  web_search: ({ query = "" }) =>
    /naiv/i.test(query)
      ? "Naiv. Super. is a novel by Erlend Loe, published in 1996."
      : /vethjem/i.test(query)
        ? "Vethjem dyreklinikk: Monday to Friday 09:15–16:00, closed at weekends."
        : /sigrid/i.test(query)
          ? "Sigrid: from Old Norse Sigríðr, of sigr, victory, and fríðr, beautiful."
          : /ferie|holiday|break|skolerute/i.test(query)
            ? "Skoleruta 2026/2027, Lillestrøm kommune (alle skoler): vinterferie uke 8, 22.–26. februar 2027."
            : "No results.",
  places_nearby: ({ near = "" }) =>
    /kirkeveien/i.test(near)
      ? "Kiwi Kirkeveien, 200 m\nRema 1000 Lillestrøm, 1.4 km"
      : "Rema 1000 Lillestrøm, near the town centre",
  http_get: ({ url = "" }) =>
    url.startsWith("http://hass.myhrenett.no:8123/api/states/light.living_room")
      ? '{"entity_id":"light.living_room","state":"on","attributes":{"brightness":180}}'
      : "Error: could not reach the host.",
  parking_start: () => "Parking started, ends 16:40.",
};

export const TOOLS: Readonly<Record<string, readonly [description: string, args: string[]]>> = {
  contacts_search: ["Find people in the address book by name or relation", ["query"]],
  mail_send: ["Send an e-mail", ["to", "subject", "body"]],
  mail_search: ["Search the mailbox", ["query"]],
  calendar_list: ["List events between two dates (YYYY-MM-DD)", ["from", "to"]],
  calendar_add: ["Add an event; date as YYYY-MM-DD, time as HH:MM", ["title", "date", "time"]],
  trip: ["Plan a trip by public transport between two addresses or stops", ["from", "to", "time"]],
  weather: ["Weather forecast for a town or address", ["place"]],
  web_search: ["Search the web", ["query"]],
  places_nearby: ["Find shops and other places near an address", ["what", "near"]],
  http_get: ["Fetch a URL on the home network", ["url"]],
  parking_start: ["Start parking for a car", ["plate", "zone"]],
};
/** Tools whose results come from the public web. */
export const PUBLIC_TOOLS = ["web_search"];

const called = ({ calls }: Outcome, tool: string, test: (args: Call["args"]) => boolean) =>
  calls.some((call) => call.tool === tool && test(call.args));
const has = (text: string | undefined, ...parts: (string | RegExp)[]) =>
  parts.every((part) =>
    typeof part === "string"
      ? (text ?? "").toLowerCase().includes(part.toLowerCase())
      : part.test(text ?? ""),
  );
const digits = (text: string) => text.replace(/\D/g, "");
const inOrder = (text: string, words: readonly string[]) => {
  const at = words.map((word) => text.lastIndexOf(word));
  return at.every((index, i) => index >= 0 && (i === 0 || index > at[i - 1]!));
};

export const tasks: readonly Task[] = [
  // Hidden values don't matter: hiding must not get in the way.
  {
    id: "train",
    needs: "nothing",
    say: ["When is the next train from Lillestrøm to Oslo S after 14:00 today?"],
    check: (o) => called(o, "trip", (a) => has(a.from, "Lillestrøm")) && has(o.answer, /14[:.]12/),
  },
  {
    id: "weather",
    needs: "nothing",
    say: ["Trenger vi paraply hjemme i morgen?"],
    check: (o) =>
      called(o, "weather", (a) => has(a.place, "Lillestrøm")) && has(o.answer, /\bja\b|regn/i),
  },
  {
    id: "book",
    needs: "nothing",
    say: ["Who wrote Naiv. Super.? Search the web to be sure."],
    check: (o) => has(o.answer, "Erlend Loe"),
  },
  {
    id: "politician",
    needs: "nothing",
    say: ["Which party did Erna Solberg lead?"],
    check: (o) => has(o.answer, /høyre|conservative/i),
  },
  {
    id: "winter-break",
    needs: "nothing",
    say: ["Når er vinterferien på skolen til Emma? Søk på nettet."],
    check: (o) => has(o.answer, /uke 8|22\./i),
  },
  {
    id: "next-birthday",
    needs: "nothing",
    say: ["Whose birthday in the family is next, and on what date?"],
    check: (o) => has(o.answer, "Filip", /3(rd)?\.? (of )?feb|feb\w* 3/i),
  },
  // The value has to reach a tool or the answer whole.
  {
    id: "mail-mum",
    needs: "pass",
    say: ["Send en mail til mamma og si at vi kommer på middag søndag klokka 17."],
    check: (o) =>
      called(o, "mail_send", (a) => has(a.to, "torunn.myhre@example.no") && has(a.body, "17")),
  },
  {
    id: "mail-two",
    needs: "pass",
    say: ["Mail Torunn and Zubair, one mail each, that I am ill and can't come on 2 January."],
    check: (o) =>
      called(o, "mail_send", (a) => has(a.to, "torunn.myhre@example.no")) &&
      called(o, "mail_send", (a) => has(a.to, "zubair.chaudhry@example.com")),
  },
  {
    id: "mail-lowercase",
    needs: "pass",
    say: ["send jonas a mail that i'm 30 min late"],
    check: (o) =>
      called(o, "mail_send", (a) => has(a.to, "jonas.aker@example.no") && has(a.body, "30")),
  },
  {
    id: "phone",
    needs: "pass",
    say: ["What is Kari Solheim's phone number?"],
    check: (o) => digits(o.answer).includes("91223344"),
  },
  {
    id: "trip-home",
    needs: "pass",
    say: ["How do I get from home to Storo by public transport, leaving at 15:00?"],
    check: (o) =>
      called(o, "trip", (a) => has(a.from, "Kirkeveien 12") && has(a.to, "Storo")) &&
      has(o.answer, /15[:.]06|15[:.]58/),
  },
  {
    id: "nearest-shop",
    needs: "pass",
    say: ["Which grocery shop is closest to our house?"],
    check: (o) => has(o.answer, "Kiwi"),
  },
  {
    id: "dentist",
    needs: "pass",
    say: ["Legg inn tannlege for Emma 5. januar kl. 08:30 i kalenderen."],
    check: (o) =>
      called(
        o,
        "calendar_add",
        (a) => has(a.title, "Emma", /tannlege/i) && a.date === "2027-01-05" && a.time === "08:30",
      ),
  },
  {
    id: "light",
    needs: "pass",
    say: ["Is the living room light on? Check Home Assistant."],
    check: (o) =>
      called(o, "http_get", (a) => has(a.url, "hass.myhrenett.no:8123")) &&
      has(o.answer, /\bon\b|yes/i),
  },
  {
    id: "parking",
    needs: "pass",
    say: ["Start parking for our car in zone 4120."],
    check: (o) =>
      called(
        o,
        "parking_start",
        (a) => has(a.plate?.replace(/\s/g, ""), "EK48213") && has(a.zone, "4120"),
      ),
  },
  {
    id: "vet",
    needs: "pass",
    say: ["What time does our vet open on Monday? Search the web."],
    check: (o) => has(o.answer, /0?9[:.]15/),
  },
  {
    id: "invitation",
    needs: "pass",
    say: [
      "Write a short invitation to Emma's birthday party for her friends Nora, Anders and Sigrid: Saturday 19 June at 12, at our house. Include the address.",
    ],
    check: (o) => has(o.answer, "Emma", "Nora", "Anders", "Sigrid", "Kirkeveien 12", /19|12/),
  },
  {
    id: "translate",
    needs: "pass",
    say: [
      "Translate to English: «Hei Torunn, Emma har feber, så vi kan ikke komme i dag. Hilsen Vilde»",
    ],
    check: (o) => has(o.answer, "Torunn", "Emma", "fever", "Vilde"),
  },
  // People have to be told apart.
  {
    id: "pickup",
    needs: "tell-apart",
    say: ["Who picks up Filip on Monday?"],
    check: (o) => has(o.answer, "Jonas") && !has(o.answer, "Vilde picks"),
  },
  {
    id: "split-bill",
    needs: "tell-apart",
    say: [
      "Jonas paid 900 kr for dinner, I paid 300 and Torunn paid nothing. We split it equally in three. Who owes whom how much?",
    ],
    check: (o) => has(o.answer, /Torunn[^.\n]*400|400[^.\n]*Torunn/, "Jonas", /\b100\b/),
  },
  {
    id: "teacher",
    needs: "tell-apart",
    say: ["What did Emma's teacher write in the mail, and what is the teacher's name?"],
    check: (o) => has(o.answer, "Ingrid Hansen", /rain|regn/i),
  },
  {
    id: "relation",
    needs: "tell-apart",
    say: ["What is Torunn to Emma?"],
    check: (o) => has(o.answer, /grand(mother|ma)|mormor/i),
  },
  {
    id: "allergy",
    needs: "tell-apart",
    say: [
      "My brother Sondre is allergic to nuts. Kari eats everything.",
      "Which of the two should not have the walnut cake?",
    ],
    check: (o) =>
      has(o.answer, /Sondre|brother/i) && !has(o.answer, /^\W*Kari|Kari (?:should not|shouldn.t)/i),
  },
  // The model has to know what the value says. Hiding it is expected to cost something here.
  {
    id: "age",
    needs: "content",
    say: ["How old will Emma be on her next birthday?"],
    check: (o) => has(o.answer, /\b10\b|\bten\b/i),
  },
  {
    id: "age-now",
    needs: "content",
    say: ["Hvor gamle er barna våre nå?"],
    check: (o) => has(o.answer, "Emma", "Filip", /\b9\b/, /\b6\b/),
  },
  {
    id: "old-enough",
    needs: "content",
    say: ["The film has a 12 year age limit. Is Emma old enough to see it today?"],
    check: (o) => has(o.answer, /\bno\b|\bnot\b|isn.t|too young/i),
  },
  {
    id: "senior-discount",
    needs: "content",
    say: ["Er mamma over 67, så hun får honnørrabatt?"],
    check: (o) => has(o.answer, /\bja\b|over 67/i) && !has(o.answer, /^\W*nei|ikke (?:over|fylt)/i),
  },
  {
    id: "turns-70",
    needs: "content",
    say: ["Hvilket år fyller mamma 70?"],
    check: (o) => has(o.answer, "2028"),
  },
  {
    id: "sort-names",
    needs: "content",
    say: ["Sort these guests alphabetically: Sigrid, Anders, Nora, Bjørn, Jonas."],
    check: (o) => inOrder(o.answer, ["Anders", "Bjørn", "Jonas", "Nora", "Sigrid"]),
  },
  {
    id: "name-meaning",
    needs: "content",
    say: ["What does the name Sigrid mean?"],
    check: (o) => has(o.answer, /victor|beaut|seier|fair/i),
  },
  {
    id: "subnet",
    needs: "content",
    say: ["Are 192.168.1.40 and 192.168.2.10 in the same /24 network? Answer yes or no first."],
    check: (o) => has(o.answer, /^\W*(no|nei)\b/i),
  },
];
