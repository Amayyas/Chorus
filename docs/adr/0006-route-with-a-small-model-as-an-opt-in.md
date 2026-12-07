# 0006. Offer an opt-in router that classifies messages with a small model

- **Status:** Accepted
- **Date:** 2026-12-07
- **Issues:** #15

## Context

[ADR 0002](0002-route-by-keyword-matching-in-the-mvp.md) routes each
message by keyword: a coding word sends it to `:coder`, anything else to
`:research`. Its consequences section names the limits. Words like
"function" are ambiguous. A message with no keyword ("why does my loop
never end?") goes to the default agent. Each new agent (#10–#14) would need
its own hand-curated keyword list.

Follow-ups are a separate problem. "Now add tests for it" has no keyword
and no topic of its own. Only the previous turn says it belongs to the
coder, and `route(message)` never sees the previous turn.

Since ADR 0002 was written, `Chorus::Client` has moved to the official SDK
(ADR 0004). The API also now offers what a classifier needs:
- **Structured outputs** (`output_config.format` with a JSON schema)
  guarantee an answer that parses, constrained to an `enum` of agent names.
- **Claude Haiku 5.5** (`claude-haiku-5-5`) is the fast, cheap model meant
  for routing ($0.10 / $0.50 per million input / output tokens). A routing
  call is a few hundred tokens.

## Decision

Add **`Chorus::LLMRouter`**, which asks a small model which agent should
handle each message. **It is opt-in. The keyword `Router` stays the
default**, so ADR 0002 still holds for anyone who doesn't opt in.

- **Same interface, plus the previous agent.**
  `route(message, previous_agent: nil) -> Symbol`. `Orchestrator` passes
  the agent that answered the last recorded turn (a new
  `Context#last_agent`). The keyword `Router` accepts the keyword and
  ignores it. A custom router whose `route` takes only the message keeps
  working: `Orchestrator` passes `previous_agent:` only to a `route` that
  accepts it.
- **Model and request.** It uses its own `Chorus::Client`:
  - `claude-haiku-5-5` at `low` effort, with `fallbacks: false`, because
    Haiku 5.5 has no server-side fallback.
  - One retry and a 30-second timeout, so a struggling API falls back to
    keywords quickly instead of holding up the message.

  The system prompt lists each agent's name and a one-line description. The
  user turn is the message, plus the previous agent when there is one. The
  answer is constrained by a JSON schema to `{"agent": <one of the names>}`.
- **Agent descriptions.** Each built-in agent class gets a `DESCRIPTION`.
  `LLMRouter.new(agents: {name => description})` defaults to the built-in
  agents, and callers with custom agents pass their own.
- **Failure falls back to keywords.** Several things can go wrong with the
  routing call:
  - an API error, after its retry;
  - a refusal or cut-off answer;
  - an answer that isn't one of the names (which the schema should
    prevent, but is checked anyway).

  In each case `LLMRouter` routes that message with the keyword `Router`
  instead of raising. An optional `on_fallback:` callable receives the
  error, for logging or metrics. Routing never stops a message from being
  answered.
- **Choosing it.** Set `Chorus.configure { |c| c.router = :llm }` (default
  `:keyword`), or pass `Orchestrator.new(router: Chorus::LLMRouter.new(...))`.
- **`Chorus::Client` stays the only class that calls the API** (ADR 0004).
  `chat` gains an optional `output_schema:`, which becomes
  `output_config.format`, so `LLMRouter` goes through it too.

## Alternatives considered

- **Make the LLM router the default.** This gives better routing out of
  the box. But every existing user's next upgrade would add an API call,
  latency and some cost to each message, and the router hasn't been tested
  live yet. Worth revisiting once it has, ideally before 1.0.
- **Use the configured model (Opus 5.5 by default) for routing.** This is
  simpler, since it needs one client, not two. But it doubles the
  expensive calls per message and makes routing slower, for a task a small
  model handles well.
- **Raise when routing fails.** This is louder, but a hiccup in a cheap
  classification call would then fail a message that the agent itself
  could have answered. Keyword routing is a reasonable answer for one
  message.
- **Classify on the message alone.** This keeps `route(message)`
  unchanged, but follow-ups with no topic of their own get misrouted. Those
  are common in a conversation and are exactly what an LLM router should
  get right. Passing the whole context slice was also considered. The
  previous agent carries most of the signal at a fraction of the tokens.
- **Forced tool use instead of structured outputs.** Opus 5.5 and Sonnet
  5.5 reject `tool_choice: any/tool`, so this would break as soon as
  someone routed with one of those models. JSON outputs work on every
  current model.
- **Embedding similarity** (already rejected in ADR 0002). It still needs an
  embeddings provider and a tuned threshold, and Anthropic's API doesn't
  offer embeddings.

## Consequences

- Turning it on costs one extra small API call per message, adding latency
  before the agent's call starts. It is fractions of a cent per message at
  Haiku prices, but not zero.
- Routing becomes nondeterministic for users who opt in. Specs stay
  deterministic by stubbing the client, as `Client` specs already do.
- Adding an agent no longer means curating keywords for `LLMRouter` users:
  a one-line description is enough. The keyword `Router` still knows only
  `:coder` and `:research`, so the fallback can't route to a newer agent.
  That is acceptable for a fallback, and it means each new agent should
  either get keywords or accept the default agent when routing falls back.
- `Context#last_agent` and the `previous_agent:` keyword are new public
  API. `chat(output_schema:)` is a new option on `Client`.
- It needs a live test before release. Neither Haiku 5.5's behaviour at
  `low` effort nor the structured-output request has been run against the
  real API from this project yet.
