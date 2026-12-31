# 33. A second message can be answered while a long turn runs

Proposed; nothing here is built yet.

A room answers one message at a time. When the assistant spends ten minutes in the browser for Bo, Ann's "what time is dinner?" waits in the queue (`followUp`), or joins Bo's answer and turns it to something else (`steer`). A shared room needs a third way: answer Ann now, beside Bo.

Pi Durable runs one run per conversation, and much of Nudge relies on it: `turnOf` finds whose turn a tool call belongs to from the newest message in its conversation, `Spending` finds who pays the same way, and the projection takes everything between two messages for one answer. Two runs in one transcript would give Bo's tools Ann's private values and Ann the bill for Bo's browsing.

**A parallel answer runs in a fork of the room's conversation, a lane.** `sides` in the directory gets lanes too, marked as such, so `roomOf` finds the room and memory, lists, connectors and approvals are the room's own. Turn, untrusted sources (ADR 20), values (ADR 9) and spend then come out right without new code, since each is worked out per conversation. Unlike a watch's side conversation, a lane shows in the room and raises room events.

**It is asked for.** `whenBusy` gets a fourth value, `"parallel"`. In an idle room it means nothing special. The server's default stays `followUp`, so older clients and bridges change nothing. The apps send `parallel` when someone else's message is being answered; your own next message still queues, since it is mostly about the first, with "Answer now" on it while it waits. At most three answers run in a room at once, the room's own included; past that a message queues. Fired nudges, watches and approval outcomes never open a lane.

## What the second turn sees

**The room as it was before the running turn began.** The fork is cut at the last entry before the first input of the run in progress. A cut in the middle would show the model a question it might answer again and tool calls without results.

**And a line about what is running.** Ann's message starts with a note from Nudge: another answer is under way, to Bo's message from 14:02, quoted and cut short; leave it alone, and say so if this message is about it. When that message is private to someone else, the note says only that. The running turn isn't told about the second one.

**A lane goes on while the room is busy.** The next parallel message goes to a lane that is idle, so "and tomorrow?" sees the answer about today. If every lane is busy, a new one is forked from the newest lane, cut before what that is answering. A message sent once the room's own conversation is idle goes there, as today.

Memory, lists and other documents are shared and changed in commits, so both turns see each other's changes there. What an extension keys by conversation must be keyed by the room's: the browser's and desktop's profiles would otherwise be new and logged out in a lane. Their tasks on one profile already take turns, so a second `browse` waits for the first.

## The order in the history

**People see messages in the order they were sent.** When a parallel message is accepted, the room's transcript gets a `nudge.parallel` entry naming the lane and the message in it. It has no model content, so Pi Durable places it at once, even mid-run, and the model never sees it. The projection shows the lane's message and answer there, after the answer that was running, which keeps growing above. Nothing moves when either finishes. The items keep the ids they have in the lane, and history pages, card presses and card updates follow the entry to the lane.

**The model gets finished answers in the order they end.** When the room's conversation is idle, with nothing queued, each finished parallel turn is added to it as one `nudge.parallel-turn` entry: the message, the answer's text, tool calls and results. That is what an ordinary turn leaves, so "show me the second one" works later, and the model doesn't see itself claiming things it called no tool for. The projection skips the entry. The commit that adds it checks `pi.live` and `pi.inbox` and marks the turn as added, so it happens once, also after a restart; turns left over are added at open. The clock time in each message tells the model when it was sent.

- **Never in the middle of a run.** The next request would end with an assistant message, which newer Claude models refuse, and the running turn would read an exchange that isn't its own.
- **Without its thinking.** Newer Claude models tie a thinking block to the exact conversation it was written in and refuse the request when it turns up in another.

A lane is closed when the room is idle and all its turns are added. Its transcript stays, as the timeline reads it.

## Approvals

**An approval belongs to the turn that asked.** It is filed in the room as now, with the same ids, the same limit of 20 pending and the same standing rules, and `requestedBy` and `privateTo` come from the lane's own turn. One turn waiting for a yes holds up nothing in the other. Whether a rule applies (ADR 31) depends on what that turn read: a page Bo's turn opened doesn't make Ann's ask.

**The outcome goes back to where it was asked.** Today `Approvals.tell` queues it in the room's conversation, where it would wait for Bo's ten minutes. The approval gets a `conversationId`, and its outcome goes to that lane while it is open, else to the room. The answer to it is one more turn in the lane, with a `nudge.parallel` entry of its own. What the action cost is booked there too.

## Stop per turn

**`POST /rooms/<id>/abort` takes an optional `answer`,** the id of the timeline item. It stops that answer alone and leaves the queue and the other answers. If it has already ended, nothing happens, so a late press can't stop the next one. For the room's own run this means aborting the run's current task (`pi.live` names it, and it changes with every round) rather than the conversation, since Pi Durable's `Conversation.abort` also withdraws what is queued; Nudge then has to start the queue again, which Pi Durable leaves standing after an aborted run.

**Without `answer` it stops everything in the room,** lanes and queue included. That is what someone means who has one Stop button, an older app or a bridge's `/stop`.

Anyone in the room may stop any answer, as now. A stopped parallel answer shows as stopped, and is added to the room's conversation with the steps it finished.

**Clients learn of it through `live`:** `live.answers: { id, status? }[]` lists the running answers, each with its own retry or compaction status. `running` stays, and is true when any runs. `steer` takes the same optional `answer`; without it, it joins the room's own run, or starts a turn when there is none.

## Budget

**Each answer is booked to whoever asked for it.** `Spending` already keeps who is being answered per conversation and counts side conversations for their room. A fork starts with an empty `pi.usage`, so nothing is booked twice, and `nudge.parallel-turn` adds no usage.

**The limits stay as they are, a little looser.** A player's limit is checked when they send, the assistant's before every request. Spend is booked after a response, so with three answers running, up to three requests can pass the assistant's limit where one could before. The cap of three is the bound; reserving money for requests whose price isn't known isn't worth it.

A parallel answer costs what it would have cost in the queue, plus reading the room's history once more, from the cache when it is still warm, and adding the turn to the room.

## Prompt caching

Providers cache a prefix, so the fork pays off only if a lane's first request starts with exactly what the room has sent before.

- **Same sections, tools and model.** Today `members` finds only a room's own conversation, and `personal` and `places` leave side conversations out. In a lane all three must render as in the room, or its first request carries a changed prompt, and with providers that take only one system prompt nothing is reused. The note about the other answer is in the message, not in a section. A test compares the two requests up to the cut.
- **The cut is often warm, not always.** The room's previous turn cached everything up to its own last request, so only its final answer is new. Anthropic keeps an entry for five minutes from the start of the last request that used it, and the running turn reads newer entries of its own, so late in a long turn the one the lane needs may be gone. The lane then pays for the history once. Measure how often before paying for longer caching.
- **Same cache key, where it is only that.** Pi Durable gives a fork a new session id, which goes to OpenAI as `prompt_cache_key` and can send the request to a machine without the cache. `RedactingModels` puts the room's id back for providers that use it only as a key, not where it names an open connection, as with Codex.
- **Adding a turn only appends.** It never changes what the room sent before, so the room's cache, and the thinking in it, stay valid. The turn itself is paid for once more there, as new input.

## Why not

- **Two runs in one transcript.** Pi Durable doesn't do it, and turns, privacy and spend would all need a new way to tell whose entry is whose.
- **An empty side conversation, as watches have.** Simple, but it doesn't know what was said a minute ago, and caches nothing of the messages.
- **Adding only the question and answer.** Fewer tokens, but later questions about a result would mean looking it up again.
- **Moving the long turn to the background instead.** We can't tell a turn will be long until it is, and a run can't change conversation.

## What this doesn't do

- A message already queued when the room's run ends starts in the same commit, so it is answered before finished parallel turns are added and doesn't see them. Fixing that needs a write in Pi Durable that waits for the end of a run; now a write is placed after the next tool round.
- The two turns don't coordinate. Asked for the same thing twice, both may do it; approvals are what stops a double booking.
- If the room's history is nearly full, a lane may have to compact its own copy first, and pays for that.
- A room whose very first message is still being answered has nothing to fork. The second then starts in an empty lane with the note.

Built in this order: lanes, the added turns and approvals in core, then `live.answers`, `answer` on abort and steer, and the projection, then the Rust client and the apps. Until a client knows `parallel`, nothing changes for it, except that it may see two answers with status `running`.

Extends ADR 5, 6, 8 and 9.
