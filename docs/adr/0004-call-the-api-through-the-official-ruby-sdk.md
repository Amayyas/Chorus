# 0004. Call the Anthropic API through the official Ruby SDK

- **Status:** Accepted
- **Date:** 2026-12-07
- **Issues:** #6, #9

## Context

`Chorus::Client` talks to the Messages API with hand-written `net/http`
code, and Chorus has no runtime dependencies. That was enough for the MVP,
but the HTTP layer keeps accumulating work that has nothing to do with
orchestration:

- **#6:** no retries. A 429 (rate limit), 5xx, 529 (overloaded) or dropped
  connection fails the call outright, and every HTTP error is the same
  generic `Chorus::APIError`. Doing this properly means exponential backoff
  with jitter, honouring the server's `retry-after` and `x-should-retry`
  headers, not retrying a 429 that means the monthly spend cap was reached,
  and a typed error per status.
- **#9:** the request shape is only checked by specs that stub `Net::HTTP`.
- Up next: streaming (needed for answers longer than ~16k tokens), tool
  use for a web-search agent (#11), and keeping up with beta headers and
  new API versions (0.4.0 had to hand-roll both).

Anthropic's Ruby SDK (the `anthropic` gem, 2.17.0, Ruby >= 3.2 like Chorus)
already does all of this, and is maintained alongside the API.

## Decision

`Chorus::Client` becomes a thin wrapper around `Anthropic::Client`, calling
`client.beta.messages.create` (the beta surface, because refusal
`fallbacks` are a beta). Chorus adds the `anthropic` gem as its first
runtime dependency.

What stays the same for Chorus users:

- `Chorus::Client.new(api_key:, model:, effort:, fallbacks:)` and
  `#chat(system_prompt:, messages:, max_tokens:) -> String`, with the same
  defaults (Claude Opus 5.5, `medium` effort, fallbacks on, 16000
  `max_tokens`).
- `Chorus::RefusalError` / `Chorus::TruncatedResponseError` (from
  `stop_reason`), and the joined text of every `text` block.
- **Chorus's own error classes.** SDK exceptions are translated, so callers
  never need to rescue `Anthropic::Errors::*`, and existing
  `rescue Chorus::APIError` clauses keep working. `Chorus::APIError` gains
  `#status` and `#error_type`, plus a few subclasses for the cases callers
  handle differently: `AuthenticationError` (401/403), `RateLimitError`
  (429), `OverloadedError` (529) and `ConnectionError` (no response). The
  SDK exception stays available as `#cause`.

What changes:

- **Retries and timeouts come from the SDK** (closes #6): up to 2 retries
  on 408/409/429/5xx and connection errors, backoff from 0.5 s to 8 s with
  jitter, `retry-after` honoured; 400/401/403/404 fail at once. Exposed as
  `Client.new(max_retries:, timeout:)`, defaulting to the SDK's 2 and 600 s.
  Chorus does not add a retry loop of its own on top.
- **Credentials:** when `api_key:` is not given, the SDK resolves them
  (`ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, or an `ant auth login`
  profile), instead of only `ANTHROPIC_API_KEY`. `MissingAPIKeyError` is
  still raised when none is found.
- **Specs stub HTTP, not the SDK** (with WebMock), so they check the JSON
  the SDK actually sends and parses: the HTTP contract #9 asks for.

## Alternatives considered

- **Keep `net/http` and implement #6 ourselves.** No dependency, about one
  more file of code. Rejected because it only solves #6: streaming, tool
  use, typed responses and API-version changes would each need the same
  hand-rolled treatment, and a homegrown retry loop is the kind of thing
  that quietly diverges from what the API expects (`x-should-retry`,
  spend-cap 429s). Worth revisiting only if a zero-dependency gem becomes
  a hard requirement.
- **Use the SDK but let its exceptions through.** Less code, but every
  caller's `rescue Chorus::APIError` would silently stop matching, and
  Chorus's public error surface would change whenever the SDK's does.
- **Expose the SDK client directly** (`Chorus::Client` = `Anthropic::Client`).
  Agents would then depend on the SDK's request and response shapes,
  defeating the point of having one class that owns the API (`Client` is
  still "the only class allowed to talk to the API").

## Consequences

- #6 is closed by configuration rather than code, and #9's request-shape
  coverage comes from the WebMock specs.
- Chorus now has runtime dependencies (`anthropic` and what it pulls in,
  such as `connection_pool`). `bundler-audit` already scans them, and
  Dependabot will propose updates.
- Retries multiply worst-case latency: with a 600 s timeout and 2
  retries, a single `chat` can take up to ~30 minutes before failing.
  Callers who need a tighter bound set `timeout:` / `max_retries:`.
- `READ_TIMEOUT`, `ANTHROPIC_VERSION`, `API_URL` and `FALLBACK_BETA`
  disappear or become pass-throughs: the SDK owns them. Raising the API
  version becomes an SDK upgrade.
- Streaming, tool use and token counting become available without new
  HTTP code, which lowers the cost of #11 and of longer answers.
