# 0009. Let a memory agent read a capped transcript of the whole conversation

- **Status:** Accepted
- **Date:** 2026-12-07
- **Issues:** #10

## Context

[ADR 0001](0001-slice-context-instead-of-replaying-history.md) gives every
agent a slice instead of the whole conversation:
- its own recent exchanges in full;
- its own older work as a one-line list of subjects;
- what the other agents did, as another one-line list of subjects, each
  truncated to 60 characters.

That keeps calls cheap, but it means no agent can answer questions *about*
the conversation:
- "What did I ask you about earlier?"
- "What did the coder suggest for the parser?"
- "Remind me what we decided."

The coder can't see the research agent's answers, and nobody sees more than
a subject line of another agent's work.

Since ADR 0008 the history can also outlive the process, so these
questions can cover a conversation spread over days and restarts.

## Decision

- **A default `:memory` agent.** `Chorus::Agents::MemoryAgent` answers
  questions about the conversation itself, from a transcript of it. It
  sits next to `:coder`, `:research` and `:web` in every default
  `Orchestrator`.
- **It reads a transcript, capped by exchange count.** It gets the most
  recent `max_turns` exchanges (default **30**) in full. Each exchange is a
  user message plus whatever was recorded after it. Older exchanges are
  counted, not shown ("(42 earlier exchanges omitted)"). This counts the
  same way as ADR 0003: simple and predictable.
- **As one message, not replayed turns.** The transcript is sent as text in
  a single user message (`User: …` / `coder: …`), followed by the
  question. Replaying other agents' answers as assistant turns would make
  the memory agent believe it wrote them, and the speaker of each line
  would be lost.
- **Agents may build their own slice.**
  - `Agent#slice_from(context, task)` is new. By default it returns
    `context.slice_for(name, task)`, which is today's behaviour.
    `MemoryAgent` overrides it to return `context.transcript_for(task,
    max_turns:)`.
  - `Orchestrator` asks the agent for its slice. An agent object that
    doesn't respond to `slice_from` (a custom one not built on
    `Chorus::Agent`) still gets `slice_for`.
- **Routing.**
  - The keyword `Router` gets `MEMORY_KEYWORDS`: `remember`, `recall`,
    `earlier`, `previously`, `forgot`, `forget`.
  - The order is coder, then memory, then web, then research. A coding word
    still wins, so "fix the bug I mentioned earlier" stays with `:coder`,
    and nothing that went to `:coder` before changes agent. "What was the
    latest thing I asked?" goes to memory, not web.
  - `LLMRouter` picks it from its `DESCRIPTION`.

## Alternatives considered

- **Cap by character budget** (e.g. ~200,000 characters). This bounds
  each call's cost more tightly, but the number of exchanges seen then
  varies with their length, and ADR 0003 already chose counting. Worth
  revisiting if long answers make memory calls expensive in practice.
- **No cap.** This is the simplest, but the cost grows with the
  conversation forever, which is the very thing ADR 0001 exists to avoid,
  and a long conversation would eventually overflow the context window.
- **Replay the history as alternating turns.** It fits the Messages API's
  shape, but it hides who said what. The memory agent would read the
  coder's answers as its own.
- **Make it opt-in.** That changes nothing for existing users, but leaves
  the default setup unable to answer the most natural questions about the
  conversation. Keyword routing keeps the change narrow: only messages
  with a memory word and no coding word move.
- **Give every agent more of the history** instead of adding an agent.
  That raises the cost of every call to serve a few questions, and undoes
  ADR 0001.
- **Use the transcript only for summaries, as #16 and #19 propose.** Those
  change how *other* agents see the past. This agent answers questions
  about the past directly. The two are complementary.

## Consequences

- The default setup can answer questions about the conversation, its
  earlier parts included, and across restarts when a store is configured.
- **Cost:** a memory call sends up to 30 full exchanges. Each can hold a
  long answer, so it costs much more than a sliced call. The count bounds
  it only indirectly, and `max_turns:` lowers it. Only messages routed to
  `:memory` pay it.
- **Behaviour change:** a message with a memory word and no coding word now
  goes to `:memory`. Before, it went to `:research`, or to `:web` when it
  also had a time word.
- "Remember that I prefer tabs" goes to the memory agent. It acknowledges
  the note, and the note is in the history from then on. There is no
  separate long-term memory beyond the conversation itself.
- `Agent#slice_from` is a new extension point that later agents can use,
  for example a reviewer (#13) that needs another agent's full answer.
- The memory agent sees every agent's full answers, within its cap. Other
  agents still see only their slices.
