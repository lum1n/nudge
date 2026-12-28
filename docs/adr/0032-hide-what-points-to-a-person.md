# 32. Hide what points to a person by default

ADR 15 made names, street addresses, hosts, birth dates and the like readable, since hiding them had broken trips and API calls. The model view then showed what that means: every request carried the names of the people in the home, and their hosts and user names. The view was right, that is what the provider got. That isn't what people expect of an assistant built for privacy.

What broke in ADR 15's time was mostly the local model, which took "The", "POST" and "Home" for names, and hidden places. Neither is needed to hide people.

**What points to a person or their home is hidden by default, found by rules and lists.** Added to ADR 15's list:

- people's names (`NAME`): players' names, whole and in parts, from the moment they are added; first names from Statistics Norway's name statistics, without those that are also everyday words or places; and the surname after one
- street addresses and their postcodes, but not the town: an address has one placeholder, with and without what follows it, and the model still knows where to look up the weather. Also licence plates and VINs, user names
- the year of a birth date (`BIRTHYEAR`). The day and month stay, so birthdays still work
- hosts, domains and IP addresses that aren't well-known public ones
- smaller organisations, such as a school, kindergarten or housing association

**Places, stations and well-known names stay readable.** Trips, weather and searches need them, and hiding places caused most of what the rules cost. The local model stays opt-in, and still hides places and whole birth dates too.

**Where a text comes from decides what is looked for.** Known values are hidden everywhere. New ones are looked for by source:

| Source                                                                   | Names and the like | Hosts and IP addresses    |
| ------------------------------------------------------------------------ | ------------------ | ------------------------- |
| What people write, settings, memory, other tools                         | yes                | yes                       |
| `webTools` (browser, feeds), the assistant's own answers, approval texts | yes                | no: most are public sites |
| `publicTools` (web search, public pages)                                 | no                 | no                        |

**A value is hidden no more widely than it has to be.** A birth year, a user name or a first name that is also a word is hidden only where a rule finds it, not in every text from then on. A player called "Bo" is hidden only written just so. A user name has a placeholder of its own, so `/home/ann` never comes back as `/home/Ann`.

**The model is told how to use placeholders**: that each stands for one real value, and to pass it on as it is. Tools get the real values, as before.

**`privacy.allow` applies to these rules too**, not only to the local model. It never applies to secrets, numbers, e-mail addresses or phone numbers.

**The model is told which names belong together.** "Torunn" and "Torunn Myhre" are two placeholders, so it couldn't answer "what is Torunn to Emma?" when it knew only the whole name. The first user message or tool result by which both have shown up gets a line after it: `[Names: ⟦NAME9⟧ is the first name of ⟦NAME7⟧]`. It names both people when two share a first name, covers only names in that conversation, and never changes an earlier message, so prompt caches stay valid. `redactContext` adds it, so the model view shows it too.

**Two tools do what the model can't with a value it doesn't see.** `age` works out an age, or the year someone turns one, from a birth date with its year hidden, and gives a new placeholder back (`⟦AGE1⟧`), which people read as the number. `sort_names` gives placeholders back in the values' order. Without `age`, answers read "Emma turns 2027 − 2017". And once it gave a placeholder, the model guessed at comparisons ("Emma is 9, so she meets the 12 limit"). So `at_least` answers those itself, which tells the provider only which side of a limit someone is on.

**A name beside its own e-mail address is a name**, listed or not: "Zubair Chaudhry <zubair.chaudhry@…>". The vault then hides it everywhere.

**History is rewritten once** at the next open (`REDACTION_VERSION` 3). Values ADR 15 released get their old placeholders back when a rule finds them.

**The model view shows exactly what is sent.** It used to redact once more for show, which could hide a miss.

Measured on the 256 test messages (`eval:privacy`). Tier 1 is what identifies someone directly, tier 2 what helps to; "lost" is what the model needed but didn't get:

|                      | Tier 1 readable | Tier 2 readable | Lost      | Places lost |
| -------------------- | --------------- | --------------- | --------- | ----------- |
| ADR 15's default     | 188 of 322      | 280 of 287      | 2 of 599  | 0 of 44     |
| This default         | 12 of 322       | 117 of 287      | 7 of 599  | 0 of 44     |
| With the local model | 2 of 322        | 34 of 287       | 48 of 599 | 15 of 44    |

Of the 117, 43 are places, readable on purpose. The rules were improved on these same messages, so expect somewhat worse on others.

`eval:tasks` measures the other side: whether the assistant still does its job. It runs 31 everyday tasks for a made-up household through the whole assistant, and checks what the tools got and what the person reads. On Claude Haiku 5.5, five runs each:

|                      | Tasks done | Directly identifying values sent | Indirectly identifying values sent |
| -------------------- | ---------- | -------------------------------- | ---------------------------------- |
| Everything readable  | 153 of 155 | 13 of 15                         | 19 of 20                           |
| ADR 15's default     | 154 of 155 | 8 of 15                          | 19 of 20                           |
| This default         | 149 of 155 | 1 of 15                          | 3 of 20                            |
| With the local model | 134 of 155 | 0 of 15                          | 1 of 20                            |

What this default sent was the one name kept off the lists for the test, and a vet's name. Five of its six misses are one task: whether two IP addresses share a network. A 3B local model did far worse with placeholders than without, so a small local model is better run with everything readable; nothing leaves the machine then anyway.

What this doesn't do:

- The rules miss names that aren't on the lists: uncommon and foreign first names on their own, nicknames, some in lower case. `/private`, the `ner` extension's `extraNames` and the local model cover those.
- The model can't work out what depends on the value itself, beyond ages and order: whether two IP addresses share a network, say. It says so rather than guess.
- Home towns stay readable, as places do.
- Some well-known people who share a first name with many others are hidden.
- Images people send to the model, and tools' names and descriptions, are not redacted.
- What was sent before can't be taken back.

Amends ADR 9, 15, 16 and 22.
