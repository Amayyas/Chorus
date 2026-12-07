# 0001. Slice context per agent instead of replaying the full history

- **Status:** Accepted
- **Date:** 2026-07-09 (recorded retroactively on 2026-12-07)
- **Issues:** —

## Context

The common pattern in multi-agent frameworks is to send the entire
conversation to whichever agent handles the next message. That is simple
and never loses information, but it has two costs that grow with every
turn:

- **Tokens.** Every call pays for the whole transcript, including exchanges
  that have nothing to do with the current agent's role.
- **Pollution.** A coding agent reading a long research thread (or the
  reverse) gets distracted by material outside its job.

Chorus exists to test whether a narrower context is good enough.

## Decision

The conversation is stored once, in `Chorus::Context`, and each agent is
given a **slice** of it built by `Context#slice_for(agent_name, task)`:

1. a one-line summary of what *other* agents have been asked to do (task
   subjects only, truncated — not their responses);
2. this agent's own past (task, response) pairs, for continuity;
3. the current task.

Building the slice involves no LLM call: the summary is a plain
concatenation of truncated task text.

## Alternatives considered

- **Full replay to every agent.** The baseline Chorus is positioning
  against; rejected because it is the thing being improved on.
- **No shared context at all (each agent fully isolated).** Cheapest, but an
  agent would have no idea the conversation had moved on in another
  agent's hands, and would answer as if each message came out of nowhere.
- **LLM-generated summaries of other agents' work.** Better summaries, but
  an extra API call per message (latency and cost) before the concept was
  even proven. Tracked as #16.

## Consequences

- Each call's cost is driven by the agent's own history, not by the whole
  conversation — **as long as that own history stays small.** In this
  first version it doesn't: an agent's own pairs are replayed without
  limit. See [ADR 0003](0003-cap-context-slices-by-turn-count.md) (#4).
- The other-agents summary is deliberately lossy: an agent knows *that*
  another agent handled a topic, not *what it answered*. Cross-agent
  follow-ups ("use the function the coder wrote to…") are weak until
  summaries or handoff improve (#16, #17).
- `slice_for` is the single place the slicing policy lives, so changes to
  it (capping, compression, LLM summaries) don't touch agents or the
  orchestrator.
