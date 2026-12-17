# Architecture Decision Records

Short records of significant design decisions in Chorus: what was decided,
why, and what was given up. They exist so the reasoning survives after the
conversation that produced it is gone, and so a later change can say
"this supersedes 0003" instead of quietly undoing it.

## Index

| #    | Decision | Status |
|------|----------|--------|
| [0001](0001-slice-context-instead-of-replaying-history.md) | Slice context per agent instead of replaying the full history | Accepted |
| [0002](0002-route-by-keyword-matching-in-the-mvp.md) | Route messages by keyword matching in the MVP | Accepted |
| [0003](0003-cap-context-slices-by-turn-count.md) | Cap context slices by turn count, folding older turns into a summary | Accepted |
| [0004](0004-call-the-api-through-the-official-ruby-sdk.md) | Call the Anthropic API through the official Ruby SDK | Accepted |
| [0005](0005-record-each-exchange-atomically.md) | Record each exchange atomically, so a conversation can be shared across threads | Accepted |
| [0006](0006-route-with-a-small-model-as-an-opt-in.md) | Offer an opt-in router that classifies messages with a small model | Accepted |
| [0007](0007-search-the-web-with-the-server-side-tool.md) | Add a default web search agent that uses Anthropic's server-side tool | Accepted |
| [0008](0008-persist-conversations-through-a-store.md) | Persist conversations through a pluggable store, starting with JSON Lines files | Accepted |
| [0009](0009-let-a-memory-agent-read-the-transcript.md) | Let a memory agent read a capped transcript of the whole conversation | Accepted |
| [0010](0010-review-the-previous-answer-on-request.md) | Add a reviewer agent that critiques the previous answer on request | Accepted |
| [0011](0011-split-a-request-into-a-plan-on-request.md) | Split a request into steps for several agents, when the caller asks for a plan | Superseded by [0016](0016-run-independent-plan-steps-in-parallel.md) |
| [0012](0012-let-an-agent-consult-another-through-a-tool.md) | Let an agent consult another agent partway through its answer, through a tool, as an opt-in | Accepted |
| [0013](0013-keep-a-running-summary-written-by-a-model.md) | Keep a running summary of the conversation, written by a small model, as an opt-in | Superseded by [0014](0014-summarize-long-conversations-in-layers.md) |
| [0014](0014-summarize-long-conversations-in-layers.md) | Summarize long conversations in layers, saving finished summaries in the store | Accepted |
| [0015](0015-report-the-tokens-each-message-used.md) | Report the tokens each message used, per call, through a per-message scope | Accepted |
| [0016](0016-run-independent-plan-steps-in-parallel.md) | Run independent plan steps in parallel, each seeing only the steps it needs | Accepted |
| [0017](0017-save-conversations-in-a-database-through-activerecord.md) | Save conversations in a database through ActiveRecord, one row per exchange | Accepted |
| [0018](0018-stream-answers-through-a-block-of-events.md) | Stream answers as they're written, through a block that receives events | Accepted |
| [0019](0019-give-agent-answers-a-64k-token-ceiling.md) | Give agent answers a 64,000-token ceiling, as a setting | Accepted |
| [0020](0020-stream-a-search-event-from-every-agent.md) | Stream a search event from every agent working on a message | Accepted |
| [0021](0021-report-the-usage-of-a-stream-that-fails-partway.md) | Report the usage of a stream that fails partway through | Accepted |
| [0022](0022-retry-a-stream-that-fails-before-anything-reached-the-caller.md) | Retry a stream that fails before anything reached the caller | Accepted |
| [0023](0023-return-the-sources-an-answer-cites.md) | Return the sources an answer cites | Accepted |

## When to write one

Write an ADR **before implementing** a change that alters how Chorus works
rather than just what it does — for example how context is sliced, how
messages are routed, how agents hand off, or where state is stored. A bug
fix or a new agent following an existing pattern doesn't need one.

## How

1. Copy [template.md](template.md) to `NNNN-short-title.md`, using the next
   number.
2. Open it in its own `docs:` PR, linked to the issue it decides. Discussion
   happens on the PR; merge it with status **Accepted**.
3. Add it to the index above.

ADRs are not edited after they're accepted, except to update **Status**. To
change a decision, write a new ADR and mark the old one
**Superseded by NNNN**.
