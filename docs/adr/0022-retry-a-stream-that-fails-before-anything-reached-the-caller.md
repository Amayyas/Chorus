# 0022. Retry a stream that fails before anything reached the caller

- **Status:** Accepted
- **Date:** 2026-12-10
- **Issues:** #140

## Context

Before 0.20.0, Chorus sent non-streaming requests. An overload or a
server error while the API generated an answer came back as an error
status, and the SDK retried it: up to `max_retries` times (2 by default),
waiting 0.5 s and doubling up to 8 s, minus up to 25% jitter. It retries
408, 409, 429 and 5xx statuses, and failed connections.

Since every request is streamed
([ADR 0018](0018-stream-answers-through-a-block-of-events.md)), the SDK
retries only until the stream opens. After that, the API reports a
failure as an `error` event in a stream that already answered 200, and
Chorus raises it at once: `Chorus::OverloadedError`,
`Chorus::RateLimitError` or `Chorus::APIError`. A dropped connection
raises `Chorus::ConnectionError`. So a caller that streams nothing now
gets errors the SDK used to retry until they succeeded.

ADR 0018 ruled out retrying partway through because "the caller would
receive text twice". That holds only once something has reached the
caller. Until the first `on_text` or `on_search` call, a retry is
invisible:

- a request with no callbacks, the case of `handle` and `plan` without
  a block, of routing, summaries, and of plan steps whose text isn't
  streamed;
- a request that fails while the model is still thinking, since
  thinking is never passed on.

One `Client#chat` call can send several requests: a turn resumed after
`pause_turn`, or a round of tool results. A failure in a later request
leaves the text of the earlier ones in place.

## Decision

- **Retry the request whose stream failed,** when its own stream passed
  nothing to `on_text` or `on_search`. Only that request is sent again,
  not the call's earlier ones, so text an earlier request passed on
  doesn't prevent it. The retried request's text then reaches the
  caller once, and the `:text` events joined are still the answer.
- **These failures,** the ones the SDK would retry before the stream
  opens:
  - an `overloaded_error`, `rate_limit_error` or `api_error` event;
  - a dropped connection: the stream ends before the message does, or
    the connection fails while it's read.

  Never an exception from the caller's code, another error event (an
  `invalid_request_error`, say), or a response that ends normally, even
  as a refusal or cut off.
- **The SDK's limits:**
  - **How many:** up to the client's `max_retries` retries per request,
    so `max_retries: 0` turns them off. They're counted apart from the
    SDK's retries before the stream opens, which each attempt still gets.
  - **The wait:** as the SDK waits, 0.5 s doubling up to 8 s, minus up
    to 25% jitter. A stream's headers were sent before the failure, so
    they can't ask for a longer wait.
  - **When they run out,** the last error is raised, as today.
- **Usage:** each failed attempt is billed, and is reported as it is
  today ([ADR 0021](0021-report-the-usage-of-a-stream-that-fails-partway.md)).
  A call can now count several cut-short responses, and its `partial` is
  true even when a retry then answered in full.
- **The README's "When a call fails"** says which failures are retried
  after a stream opens, and that a retry is billed.

## Alternatives considered

- **Retry only before anything reached the caller during the whole
  call.** Stricter, but a failure in the second request of a turn that
  already showed text would still be raised, though retrying it shows
  nothing twice.
- **Retry overloads and dropped connections only.** Those are the most
  likely failures partway through. But a rate limit or server error
  partway through is just as transient, and the SDK retries both before
  the stream opens.
- **A separate setting for these retries.** They could be tuned apart
  from the SDK's, at the cost of one more setting with no known need.
- **Retry after text was sent, with an event telling the caller to
  discard it.** Every caller with a block would have to handle the new
  event, and the `:text` events joined would no longer be the answer.

## Consequences

- A caller without a block gets back the resilience it had before
  0.20.0. A caller with a block gets it until the first text or search.
- **Billing and time:** a retried request bills each failed attempt. A
  call can take longer before it fails: up to `max_retries` more attempts
  per request, each with the SDK's own retries before it opens.
- **`partial` changes meaning a little:** a call with `partial: true`
  may now have an answer that is complete, whose count includes a failed
  attempt.
- **Untested live:** like every release since 0.4.0, this is tested only
  against stubs.
