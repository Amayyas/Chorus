# 0013. Keep a running summary of the conversation, written by a small model, as an opt-in

- **Status:** Superseded by [0014](0014-summarize-long-conversations-in-layers.md)
- **Date:** 2026-12-08
- **Issues:** #16

## Context

A slice ([ADR 0001](0001-slice-context-instead-of-replaying-history.md),
[ADR 0003](0003-cap-context-slices-by-turn-count.md)) tells an agent about
the rest of the conversation in two lines, built without any API call:
- `[Other agents' context]`: which agent was asked what, each request cut
  to 60 characters, at most 10 subjects.
- `[Your earlier work]`: the same for the agent's own exchanges older than
  its last `max_own_turns`.

These lines are cheap and bounded, but they keep only the first words of
each *question*, and nothing of the answers. If the research agent
explained that a library is deprecated, the coder's slice shows only
"research: Is this library still maintained?", not the answer it needs.

A model can summarize what was asked *and* concluded. That costs a call,
so the question is when to make it, and how to avoid paying it again and
again for the same exchanges.

## Decision

- **Opt-in.** `config.summaries = :llm`, or `Context.new(summaries:
  :llm)`, turns it on. The default, `:subjects`, keeps today's lines, and
  every request is then exactly what it is today. Any other value raises
  `ArgumentError`.
- **One running summary of the conversation.** With summaries on, a
  `[Conversation so far]` message replaces both subject lines in every
  slice. One summary serves every agent, so there's only one to keep
  fresh.
  - The agent's own recent exchanges still follow it, verbatim, as today.
    The summary covers them too; that overlap is the price of having a
    single summary.
  - The memory and reviewer agents build their own views, so they don't
    use it. The planner, plan steps and consulted agents use their usual
    slices, so they get it.
- **Updated incrementally, when a slice needs it.**
  - The summary records how many exchanges it covers.
  - When a slice is built and exchanges were recorded since then, one call
    folds them into the summary. The call receives the old summary and the
    new exchanges, in full.
  - In practice that's at most one call per message, with a bounded input.
    No call is made when nothing new was recorded, for example between the
    steps of a plan.
- **A small model.** `Chorus::Summarizer` calls Claude Haiku 5.5, at low
  effort, with no fallbacks, 1 retry and a 30-second timeout, like
  `LLMRouter` ([ADR 0006](0006-route-with-a-small-model-as-an-opt-in.md)).
  It is asked for at most about 200 words, keeping decisions, facts and
  open questions, and naming who said what.
- **Kept in memory.**
  - The summary lives in the `Context` and isn't saved to the store
    ([ADR 0008](0008-persist-conversations-through-a-store.md)).
  - A `Context` loaded from a store starts with no summary. Its first
    update summarizes the last 30 exchanges, with older ones counted, as
    the memory agent's transcript does
    ([ADR 0009](0009-let-a-memory-agent-read-the-transcript.md)).
  - In a web app, each request that builds its own `Context` pays that
    one rebuild call.
- **A failed summary never fails a message.** If the call fails (an API
  error, a refusal, a cut-off answer), the slice uses the subject lines
  instead, and the next slice tries again. An `on_fallback:` callback on
  the summarizer receives the error, as with `LLMRouter`.
- **Thread-safe.**
  - The summary call runs outside the `Context`'s lock, so recording and
    other reads never wait on it.
  - A second lock lets only one update run at a time. A slice that arrives
    during an update waits for it and then reuses the result, rather than
    paying for the same call twice.
  - A summary is only ever replaced by one that covers more exchanges.
- **Where the code goes.**
  - `Chorus::Summarizer` writes a summary from an old summary and new
    exchanges.
  - `Chorus::RunningSummary` holds the text, the count it covers and the
    update lock.
  - `Context` asks it for the current text when it builds a slice.

## Alternatives considered

- **On by default.** That would give everyone richer context, but every
  message would cost a call that nobody opted into. Worth revisiting once
  summaries have proved themselves on real conversations.
- **Rewrite every N exchanges**, with subjects for the newest ones in
  between. That's cheaper, but a slice would then mix two kinds of
  context, and the summary would lag behind the conversation.
- **Summarize from scratch for every slice.** That's never stale, but it
  pays again for the same exchanges on every message, and costs grow with
  the conversation.
- **Summarize only the other agents' work**, per agent, as #16 first
  proposed. Each agent would need its own summary, so a conversation
  across five agents would keep five summaries fresh.
- **Save the summary in the store.** That avoids the rebuild call after a
  restart, but stores would need a second kind of record, and every store
  would have to support it. Worth revisiting with #19, which needs
  summaries that persist.
- **Summarize synchronously after each answer**, in `handle`. The summary
  would then be ready before the next message, but every reply would wait
  on it, and the last message of a conversation would pay for a summary
  nobody reads.

## Consequences

- With summaries on, an agent learns what the other agents concluded, not
  only what they were asked.
- **Cost:** with summaries on, at most one Haiku 5.5 call per message, made
  only when new exchanges were recorded. Its input is the old summary plus
  the new exchanges, which can be long if an answer was. One more call is
  made after each restart, or per request in a web app that builds a
  `Context` per request.
- **Latency:** that call runs before the agent's own call, on the same
  message.
- **Behaviour:** with summaries off, nothing changes. With them on, a slice
  holds one `[Conversation so far]` message instead of up to two subject
  lines. `max_summary_subjects` then applies only when a summary falls
  back to subjects.
- A summary can drop or distort something an agent needed, which a
  subject line can't. It's a summary of a summary over time. #19
  (hierarchical compression) is the follow-up for long conversations.
