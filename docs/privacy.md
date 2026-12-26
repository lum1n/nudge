# Privacy

Nudge keeps private data from the model provider. Before a request leaves, it replaces these with placeholders such as `⟦EMAIL1⟧` or `⟦PHONE2⟧`:

- passwords, API keys, tokens and private keys
- Norwegian national identity numbers
- card numbers, IBANs and Norwegian account numbers
- e-mail addresses and phone numbers
- people's names: everyone who uses the assistant, their contacts, and names the rules know, such as common Norwegian first names and the surname after one
- street addresses and postcodes, user names, licence plates and VINs
- the year someone was born (the day and month stay, so it can remember birthdays)
- your own hosts and IP addresses
- smaller organisations that say where you belong, such as a school, kindergarten or housing association
- whatever someone makes private, and their personal details and location (below)

This covers every request, including tool rounds and the summaries made when a long conversation is compacted. Thinking that could hold a value is left out. A value keeps its placeholder for the life of the assistant. Tools still get the real values, so a mail goes to the real address.

The assistant still tells people apart: the same person has the same placeholder everywhere, and you and the tools see the real name. It is also told which first name belongs to which full name. For what depends on the value itself, two tools on your server do the work: they figure out ages and sort names, and the model passes on the answer without seeing it. Other such questions, like whether two of your IP addresses share a network, it can't answer.

Some things stay readable, because the assistant is of little use without them ([ADR 32](adr/0032-hide-what-points-to-a-person.md)):

- places, towns and stations, so it can plan a trip or check the weather. This includes your home town, though not your street.
- famous people, well-known companies and brands, and public sites
- names on the public web, such as in search results. A name from your own chats is hidden there too.

The rules work from lists and patterns, so they miss some names: unusual or foreign first names on their own, some written in lower case, and nicknames. Hide one yourself with `/private`, or add it to `extraNames` in the `ner` extension. When they hide a word by mistake, `"allow": ["Kiwi"]` under `privacy` in `nudge.json` keeps it readable.

For more, a small model on the server hides places and whole birth dates too, and names and organisations the rules miss, such as a vet's name on its own ("hos Vethjem"). It is off unless `nudge.json` has `"privacy": { "deep": "required" }`, which refuses requests until the model runs, or `"deep": "preferred"`, which sends them with the rules alone meanwhile. Famous people, companies, brands and big cities abroad stay readable either way. The model is GLiNER (`urchade/gliner_multi-v2.1`, Apache-2.0), run on the CPU in a process of its own. It is downloaded the first time: about 260 MB, into `server/models` beside `nudge.json`. While it reads it takes about 650 MB of memory; after two minutes with nothing to read it stops. Assistants on Cloudflare run the rules alone ([ADR 22](adr/0022-quasi-identifiers-and-local-ner.md)). Check what a room sends with **Model view**.

The history is stored with the placeholders too: messages, answers, tool results, memory, approvals and nudges. The values are kept in one place, the vault, and put back only where a person sees them (and where a tool acts on them, such as sending a mail). So forgetting a value takes it out of all history at once ([ADR 9](adr/0009-placeholders-at-rest-and-per-person-visibility.md)). The vault keeps only a hash of a forgotten value, so written out again it is still hidden behind its old placeholder, and the model never gets it; hiding it again on purpose keeps it once more, under a new placeholder. When the detectors learn more, the history is rewritten with them once, the next time the assistant opens.

In a shared room, you can keep things to yourself:

- **A value:** `/private <value>` in chat, or "Hide a value" in the web UI and the apps, keeps a value, such as an address, from the model and from everyone but you, wherever it shows. They see it as hidden. `/hidden` lists yours, and `/hidden forget <placeholder>` (or Forget) drops one for good, for everyone and the model.
- **A message:** `/whisper <text>`, or the Private switch by the message field, sends a message only you see, and the answer to it. The others see that you sent one. Approvals, nudges, facts and watches that answer makes are yours alone too. The assistant is told not to bring it up with the others; it may still, in its own words, so don't count on it for secrets from the model's memory.

Your personal details help the assistant fill in forms, write mail for you and find what is near you. Give your full name, e-mail, phone and address under **Personal details** on your profile (web and apps), and turn on **Share where I am** in the apps to tell it where you are while the app is open. Each value is yours alone in the vault: the model only ever gets placeholders for them, such as `⟦ADDRESS1⟧`, and only in your personal room and your private messages, so nobody else can have the assistant use them; tools get the real values when they act for you. They stay on your home assistant and don't travel with your profile. A new location replaces the last one, which is forgotten for good, and one within 100 m of it keeps its placeholder. In a shared room, the assistant knows where you are only after you turn on **Let the assistant know where I am** in the room's Location settings; then anyone there can ask it about what is near you, everyone in the room sees that you share it, and the place itself stays hidden from them and the model. Where the assistant knows someone's location, the room says so above the chat or under its name ([ADR 14](adr/0014-personal-details-and-location.md)).

More:

- `nudge doctor --privacy` checks the detectors against sample data. `pnpm -C packages/core eval:privacy` measures what the rules and the local model hide, and what they hide that the model needed, on 256 test messages. `pnpm -C packages/core eval:tasks` runs everyday tasks for a made-up household through the whole assistant with different privacy settings, and shows which it still gets done and what the provider was sent; it needs a model's API key in the environment, or `--local` with the address of a local model server. With the local model on, `nudge doctor` checks its files and that it finds a name.
- `NUDGE_DEBUG_REQUESTS=1 nudge chat` (or `nudge serve`) writes every request, exactly as the provider receives it, to `<database>.requests.jsonl`.
- **Model view** on a room's page in the web UI (or `GET /rooms/<id>/model-view`) shows anyone in the room what its next request sends: the instructions and sections, every message and tool call, with placeholders where the values were.

`extensions/ner` adds names the lists don't have, such as relatives' (`extraNames`). `extensions/contacts` hides the whole names, e-mail addresses and phone numbers in your address books ([Contacts](../README.md#contacts), [ADR 16](adr/0016-contacts-are-known-private-values.md)).

Images are passed through unchanged. That is why images people attach to messages reach the model only in a room where people turned `imagesToModel` on; elsewhere the model gets only a line naming each attachment ([ADR 24](adr/0024-attachments-in-chat.md)). Extensions keep their own data (connector notes, browser site notes, uploaded documents) as they stored it.
