# 0005. Record each exchange atomically, so a conversation can be shared across threads

- **Status:** Accepted
- **Date:** 2026-12-07
- **Issues:** #5

## Context

Host apps like Rails on Puma handle requests on several threads, so one
`Orchestrator` (and its `Context`) can receive two messages at once.
Nothing in Chorus says whether that is allowed. Today it works by
accident on MRI and can fail in two ways:

- **The log itself.** `Context#add_message` appends to `@messages` with
  no synchronization, while `slice_for` and `full_history` iterate over
  it. On MRI the global VM lock makes each append atomic, but nothing
  guarantees it. On JRuby or TruffleRuby a read during an append can
  raise or see a torn array.
- **Pairing, on every Ruby.** `Orchestrator#handle` records an exchange
  as two separate calls, `add_message(:user)` then
  `add_message(:assistant)`. `Context` rebuilds (task, response) pairs by
  position: a reply belongs to the user message right before it. With two
  concurrent `handle` calls the log can become `user A, user B, reply A,
  reply B`. From then on, reply A is paired with task B in every slice,
  the summary under-counts A, and nothing raises. Locking each
  `add_message` call, as #5 first proposed, would not prevent this.

The rest of the object graph is already safe to share. `Router` and the
agents don't change after construction. `Client` wraps the SDK, whose
HTTP layer uses a connection pool guarded by a lock (ADR 0004).

## Decision

- **An exchange is recorded in one step.** `Context` gains
  `record_turn(user_message:, response:, agent:)`, which appends the user
  message and the reply together as an adjacent pair. `Orchestrator#handle`
  uses it instead of two `add_message` calls. Per #55, it still records
  only after the agent has answered.
- **`Context` guards its log with a `Mutex`.** `record_turn`,
  `add_message`, `slice_for` and `full_history` all take it, so a reader
  always sees a consistent log, never half a write. Building a slice is
  fast and makes no API call, so the lock is held only briefly.
- **The API call happens outside any lock.** Concurrent `handle` calls on
  one `Orchestrator` call the API in parallel.
- **The guarantee, as the README will state it:** `Client`,
  `Orchestrator` and `Context` can be shared across threads. Concurrent
  messages never corrupt the log or mix up each other's question and
  reply. They are *not* ordered, though: each message's slice is built
  from the log as it stood when that message arrived, so two messages in
  flight at once don't see each other. Exchanges are recorded in the
  order their replies come back. The intended model is one `Orchestrator`
  per conversation, with one `Client` shared by all of them.

## Alternatives considered

- **A lock around each `add_message` only** (the fix proposed in #5).
  This protects the array but not the pairing, which is the bug that
  happens on every Ruby. Rejected.
- **Serialize `handle`: hold a lock for the whole call, including the API
  request.** This gives strict ordering, and every message sees the one
  before it. But the lock would be held for as long as the API takes,
  minutes for a long answer, and every other caller on that conversation
  would queue behind it, with request timeouts in a web app. Chat clients
  usually send one message at a time anyway, so callers who need strict
  order can serialize per conversation themselves. Worth revisiting if
  real use shows interleaved messages confusing agents.
- **Document Chorus as not thread-safe** and require one instance per
  thread. This costs nothing at runtime. But the "accident" stays: one
  shared global `Orchestrator` in a Rails initializer, the obvious first
  setup, would corrupt state silently instead of failing. A `Mutex` costs
  almost nothing next to an API call.
- **Reserve a slot for the exchange when the message arrives**, so the
  log keeps arrival order. That means recording before the agent answers
  and then filling in or removing the slot, which brings back the
  half-recorded state #55 removed. Rejected.
- **A thread-safe collection from a gem** (e.g. `concurrent-ruby`). This
  adds a dependency, and alone it fixes the array, not the pairing.

## Consequences

- A conversation can be shared from a multi-threaded server without
  silent corruption. This unblocks the Rails/Sinatra example (#35).
- Two messages in flight at once don't know about each other. A
  follow-up that arrives before the first answer is back won't see it.
  This is documented rather than prevented.
- Log order is completion order, not arrival order. `full_history` can
  therefore show a later message before an earlier one.
- `record_turn` is new public API. `add_message` stays for callers that
  build a `Context` by hand, but two separate `add_message` calls are
  still not atomic as a pair. Its documentation will point to
  `record_turn`.
- Any future storage backend (#18) must keep the same guarantee: an
  exchange is written as one unit, and reads see whole exchanges only.
- Forked processes (e.g. Puma in cluster mode) don't share memory, so
  each worker keeps its own conversations. That is unchanged, and
  persistence across workers is #18's scope.
