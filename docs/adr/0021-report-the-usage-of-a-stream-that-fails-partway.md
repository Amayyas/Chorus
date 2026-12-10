# 0021. Report the usage of a stream that fails partway through

- **Status:** Accepted
- **Date:** 2026-12-10
- **Issues:** #124

## Context

Every call's tokens go to `on_usage` and to the open `Chorus::Usage` scope,
even for a call that then raises
([ADR 0015](0015-report-the-tokens-each-message-used.md)). The
counts come from each response's final message. Since every request is
streamed ([ADR 0018](0018-stream-answers-through-a-block-of-events.md)), a
response that fails partway through has no final message, so its usage
is lost. That happens with:

- an error event partway through, such as `overloaded_error`;
- a dropped connection;
- an exception raised from `on_text`, `on_search` or the caller's block.

The responses before it in the same call are still reported. The tokens
already streamed are billed all the same, so `on_usage` undercounts
exactly when things go wrong.

The SDK keeps the message it's building in private state. But
`stream.each`, its public interface, yields the API's own events, and
two of them carry usage:

- `message_start` gives the model, the input and cache tokens, which are
  final, and a first output count;
- `message_delta` gives the running counts, with `usage.iterations`
  after a fallback and the server tool requests. The API usually sends
  it only once, at the end.

A request that fails before `message_start` has nothing billed.

## Decision

- **Count from the stream's events:** `Chorus::Client` reads every
  stream event by event, even with no `on_text` or `on_search`. It keeps
  the latest usage the stream gave: from `message_start`, then from each
  `message_delta`.
- **Report every failure after `message_start`:** an error event, a
  dropped connection, or an exception from the caller's code. The
  response is reported with the call's other responses, as a whole call
  is today. Then the error is raised unchanged. A failure before
  `message_start` reports nothing, as before.
- **A flag for incomplete counts:** `Usage::Call` gains `partial`, true
  when one of the responses it counts failed partway through, and false
  otherwise.
  - The flag is in `to_h` and the JSON.
  - It defaults to false in `Call.new`.
  - It isn't one of `FIELDS`, so totals don't sum it.
- **What a partial response's counts mean:**
  - Input and cache tokens are exact.
  - Output tokens are the last count the stream gave, a lower bound.
  - Server tool requests are counted only if a `message_delta` arrived.
  - Without one, every token goes to the model `message_start` named,
    even if a fallback model had taken over.
- **Never the SDK's private state.**
- **README:** the "Counting tokens" section says what a failed stream
  reports.

## Alternatives considered

- **Read the SDK's snapshot of the message.** It has the same counts,
  but it's private, so an SDK update could change or remove it without
  notice.
- **Report output tokens as nil when unknown.** That's more honest, but
  every total would need to skip nils, and a caller summing calls
  themselves would get an error.
- **The last count, with no flag.** It's simpler, but a caller couldn't
  tell a lower bound from a complete count.
- **Input tokens only.** It's simple to explain, but drops the output
  count Chorus does know.
- **API-side failures only,** not exceptions from the caller's code.
  The tokens are billed whatever ended the stream, so the counts would
  still fall short.

## Consequences

- `on_usage` and `usage:` count the input of every response that
  reached the model, including failed ones. Output is still undercounted
  after a failure, and `partial` says where.
- **A new key:** `to_h` and the JSON of every `Usage::Call` gain
  `partial`, which a strict consumer of that JSON will see.
- **Reading every event:** every stream is now read event by event,
  where a stream with no callbacks used to be read all at once. Only the
  Ruby work per event changes; the request is the same.
- **Untested live:** like every release since 0.4.0, this is tested only
  against stubs.
