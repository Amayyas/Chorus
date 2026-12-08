# 0010. Add a reviewer agent that critiques the previous answer on request

- **Status:** Accepted
- **Date:** 2026-12-08
- **Issues:** #13

## Context

Agents never see each other's work, except as a one-line list of subjects
([ADR 0001](0001-slice-context-instead-of-replaying-history.md)). The
memory agent ([ADR 0009](0009-let-a-memory-agent-read-the-transcript.md))
reads full answers, but it answers questions *about* the conversation. It
doesn't judge whether an answer was right.

Users often want a second look at an answer they just got:
- "Review that."
- "Critique your answer, focusing on performance."
- "Is there anything wrong with the code above?"

Today such a message goes to whichever agent its words point to. If it says
"code", the coder sees only its own slice and the request. Otherwise the
research agent sees the other agents' work as subjects, with none of the
answer it was asked to check.

ADR 0009 added `Agent#slice_from(context, task)`, so an agent can build its
own slice. A reviewer needs the answer it reviews, in full.

## Decision

- **A default `:reviewer` agent.** `Chorus::Agents::ReviewerAgent` critiques
  the previous answer when asked to. It sits next to `:coder`, `:research`,
  `:web` and `:memory` in every default `Orchestrator`. Nothing reviews
  automatically: a review costs a call only when a message asks for one.
- **It reads the last exchange.** Its slice is the most recent answer
  recorded by an agent other than `:reviewer`, in full, with the user
  message it answered and the name of the agent that gave it. Then comes
  the new message, which says what to review for ("review that, focusing on
  performance"). Its own earlier reviews are skipped, so "critique it more
  harshly" after a review still reviews the original answer.
- **As one message, not a replayed turn.** As in ADR 0009, the exchange is
  sent as text in a single user message:
  `<task>…</task>`, `<answer agent="coder">…</answer>`, then
  `<request>…</request>`. Replaying the answer as an assistant turn would
  make the reviewer believe it wrote it.
- **When there is nothing to review.** If no other agent has answered yet,
  the slice says so in place of the exchange. The reviewer either reviews
  whatever the request itself contains ("review this function: …") or says
  there is nothing to review.
- **Where the code goes.**
  - `Context#last_exchange(excluding:)` is new. It returns the latest
    answer by any agent not in `excluding`, as `{task:, agent:, response:}`,
    or nil if there is none. `task` is nil when the answer wasn't preceded
    by a user message.
  - `ReviewerAgent#slice_from` formats that exchange and the request.
- **What it answers with.** Its system prompt asks for the problems it
  finds, most important first, each with a reason. A corrected version
  follows only when the problems call for one. When the answer holds up, it
  says so briefly.
- **Routing.**
  - The keyword `Router` gets `REVIEW_KEYWORDS`: `review` and `critique`,
    as whole words.
  - They are checked **first**: reviewer, then coder, memory, web, research.
    "Review my code" goes to the reviewer, not the coder.
  - `LLMRouter` picks it from its `DESCRIPTION`.

## Alternatives considered

- **Review every coder answer automatically**, behind a setting. That is
  the agent-to-agent loop #13 started from, but it doubles the cost of
  every coder turn, and `handle` would have to return two answers. Worth
  revisiting with handoff between agents (#12, #17), where one agent can
  pass its work on to another.
- **Give the reviewer its usual slice as well**, so it remembers what it
  flagged before. That costs more on every review, for follow-ups the user
  can make explicit ("you said X was a problem; is it fixed now?").
- **Review the last answer of a named agent** ("review the coder's
  answer"). That covers more cases, but it means parsing agent names out of
  the message, and it's ambiguous when no agent is named. The last answer
  is what "review that" means almost every time.
- **Check the review words after the coder's.** "Review my code" would
  then stay with the coder, which never sees another agent's answer and
  has no instructions to critique.
- **Leave the reviewer out of the keyword router.** It would then be
  reachable only through `LLMRouter` or by registering it yourself, and the
  default setup couldn't review at all.

## Consequences

- The default setup can critique an answer just given by any agent, and
  material pasted into the request itself ("review this function: …").
- **Cost:** a review sends one full answer, which can be long, plus the
  question it answered. That is more than a sliced call, but far less than
  the memory agent's transcript. Only messages routed to `:reviewer` pay
  it.
- **Behaviour change:** a message containing "review" or "critique" now
  goes to `:reviewer`. Before, it went to `:coder` if it had a coding word,
  and otherwise to `:memory`, `:web` or `:research`. That includes
  messages that aren't asking for a critique, such as "write a review of
  the literature on sleep". `LLMRouter` can tell these apart.
- The reviewer doesn't remember its earlier reviews, and can't reach past
  the latest answer.
- `Context` gains one more read method. Like `transcript_for`, it serves a
  single agent's needs.
