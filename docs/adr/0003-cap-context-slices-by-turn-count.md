# 0003. Cap context slices by turn count, folding older turns into a summary

- **Status:** Accepted
- **Date:** 2026-12-07
- **Issues:** #4

## Context

[ADR 0001](0001-slice-context-instead-of-replaying-history.md) promises
that each agent gets a *slice* of the conversation, not a replay of it.
Two parts of `Context#slice_for` break that promise as a conversation gets
longer:

- **The agent's own history.** `own_history_for` replays every past
  (task, response) pair for the agent, in full. A response can be up to
  `Client::DEFAULT_MAX_TOKENS` (4096) tokens, so an agent's 50th call
  re-sends 49 earlier exchanges. Cost grows linearly with conversation
  length, the same cost curve as full replay, just restricted to one
  agent.
- **The other-agents summary.** `other_agents_summary` adds a subject of
  up to 60 characters for every turn another agent handled. This grows
  much more slowly, but it is still unbounded.

## Decision

Bound both, by **counting turns**, with two options on `Context.new`:

- **`max_own_turns`** (default **5**): the agent's most recent
  `max_own_turns` (task, response) pairs are kept verbatim. Older pairs are
  not dropped silently: they are folded into a single line listing their
  task subjects — the same truncated-subject format the other-agents
  summary already uses — so the agent knows what it worked on earlier,
  without the full text.
- **`max_summary_subjects`** (default **10**): any summary line — the
  other-agents summary, and the folded line for the agent's own older
  turns — keeps only its most recent `max_summary_subjects` subjects, and
  says how many older ones were omitted.

The result: a slice holds at most two summary lines of bounded length,
`2 × max_own_turns` verbatim messages and the current task, **however long
the conversation runs**. That bound is the acceptance test for #4.

Both options are set on the `Context` instance (already injectable into
`Orchestrator`). Building the slice still makes no LLM call.

## Alternatives considered

- **Cap by token budget.** Keep as many recent pairs as fit a budget. This
  bounds what is actually billed, which turn counts only do indirectly
  (five short turns and five long ones count the same). Rejected *for
  now* because it needs either an extra API call per message (the
  token-counting endpoint) or a characters-per-token estimate that drifts
  from the real count. Worth revisiting if real usage shows turn sizes
  varying enough that a turn cap gives a poor bound.
- **Turn cap without folding (drop older turns).** Simplest, but the agent
  loses any trace of what it did earlier and can contradict or repeat
  itself without knowing. Folding costs one short line.
- **LLM-generated summary of older turns.** Much better recall, but an
  extra API call per message. That is the scope of #16 and #19; the
  folded line introduced here is the seam where those can plug in later.
- **A separate cap per agent.** No agent needs it yet. Easy to add on top
  of this if one does (e.g. once #7 adds global configuration).

## Consequences

- The per-call cost of a slice stops growing with conversation length,
  which is the point of the project.
- **Behaviour change:** after `max_own_turns` exchanges, an agent no longer
  sees its oldest answers word for word, only their subjects. A follow-up
  like "change the second function you wrote" can fail once that answer has
  been folded. Users who need longer recall can raise `max_own_turns`.
- A turn cap still bounds tokens only indirectly: one very long user
  message is still sent in full. Per-message size is out of scope here.
- `slice_for`'s output for short conversations (≤ 5 turns per agent,
  ≤ 10 subjects) is unchanged, so existing behaviour and specs for typical
  short sessions are unaffected.
