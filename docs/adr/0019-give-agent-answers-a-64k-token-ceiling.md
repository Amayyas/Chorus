# 0019. Give agent answers a 64,000-token ceiling, as a setting

- **Status:** Accepted
- **Date:** 2026-12-09
- **Issues:** #121

## Context

`Chorus::Client::DEFAULT_MAX_TOKENS` is 16,000. Every agent answer uses
it: an answer from `handle`, a consulted agent, a plan step and the
planner's final answer. It was set that low for a technical reason: the
Ruby SDK refuses a non-streamed request it expects to take over 10
minutes. Since 0.20.0, every request streams
([ADR 0018](0018-stream-answers-through-a-block-of-events.md)), so that
reason is gone.

On Claude Opus 5.5, thinking can't be turned off, and it counts toward
`max_tokens` along with the answer. A long code or writing answer,
especially at `high` effort or above, can reach 16,000 and stop with
`Chorus::TruncatedResponseError`. That's a failed answer the caller is
billed for, and nothing is recorded.

What Anthropic publishes:
- **Limits:** Claude Opus 5.5 allows up to 128,000 output tokens. So does
  every other current model except Claude Haiku 4.5, which allows 64,000.
- **No number for Opus 5.5:** its section of the Effort page says only
  "at `xhigh` or `max`, set a large `max_tokens`". For Claude Opus 5 and
  earlier, the Effort page starts at 64,000. The cost guidance treats
  `max_tokens` as a backstop: the model never sees it, and an answer cut
  off by it is a failed attempt.

Other calls already set their own `max_tokens`, sized to short output:
- the plan's JSON: `PlannerAgent::PLAN_MAX_TOKENS`, 8,000;
- the router: `LLMRouter::MAX_TOKENS`, 1,024;
- summaries: `Summarizer::MAX_TOKENS`, 2,048.

## Decision

- **The default becomes 64,000.** `DEFAULT_MAX_TOKENS` becomes 64,000. It
  applies to every `Client#chat` call that doesn't pass `max_tokens:`,
  which means every agent answer: from `handle`, a consulted agent, a
  plan step, or the planner's final answer.
- **The other calls keep their own caps.** The plan's JSON, the router
  and summaries keep passing their own `max_tokens`, unchanged.
- **It becomes a setting.**
  - `Chorus.configure` gains `config.max_tokens`, defaulting to
    `DEFAULT_MAX_TOKENS`, and `Client.new` gains `max_tokens:`, defaulting
    to `config.max_tokens`, like `effort`.
  - `Client#chat` uses the client's value when the call passes no
    `max_tokens:`. A value passed to `chat` still wins.
  - `Client.new` raises `ArgumentError` unless the value is a positive
    Integer.
  - Chorus doesn't check the value against the model's limit. The API
    rejects a value that's too high with a 400, and the limits change
    with the models.
- **The README says what it costs.** `max_tokens` is a ceiling, not a
  target, so an answer that would have fit costs the same. Only an answer
  that would have been cut off can now cost more, up to the new ceiling.

## Alternatives considered

- **128,000, the model's maximum.** No answer would stop before the
  model's own limit. But a client configured with Claude Haiku 4.5 would
  get a 400 on every call, unless it also lowered `max_tokens`. And a
  runaway answer could cost twice as much as at 64,000. Worth revisiting
  if answers are cut off at 64,000 in practice.
- **32,000.** A smaller step, and a cheaper runaway answer. But long
  answers at `high` effort or above could still be cut off, and the
  published starting point is 64,000.
- **Look up each model's limit through the Models API.** The default
  would always match the model. But every new client would make an extra
  API call, and a failure there would have to be handled.
- **One value for every call,** the router and summaries included. That's
  simpler, but a runaway routing or summary call could then spend up to
  64,000 tokens on output meant to be a few hundred.
- **Only change the constant.** Without a setting, changing it would mean
  passing `max_tokens:` on every `chat` call, which agents don't expose.

## Consequences

- **Fewer cut-off answers:** long answers, especially at `high` effort or
  above, are less likely to end in `TruncatedResponseError`.
- **Behaviour change for every caller:** an answer that used to stop at
  16,000 tokens can now run to 64,000. That costs more, and takes longer,
  where it used to fail. Callers who want the old ceiling can set
  `config.max_tokens = 16_000`.
- **Haiku 4.5 still works:** 64,000 is its limit too. A model with a lower
  limit needs `config.max_tokens` set below it.
- **Untested live:** like every release since 0.4.0, the new ceiling is
  tested only against stubs until someone runs it against the API.
