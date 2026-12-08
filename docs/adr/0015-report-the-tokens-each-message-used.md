# 0015. Report the tokens each message used, per call, through a per-message scope

- **Status:** Accepted
- **Date:** 2026-12-08
- **Issues:** #102

## Context

Handling one message can take several API calls, made in different parts
of Chorus:

- the agent's own call, which may itself take several requests:
  `pause_turn` resumes ([ADR 0007](0007-search-the-web-with-the-server-side-tool.md))
  and tool rounds ([ADR 0012](0012-let-an-agent-consult-another-through-a-tool.md));
- the LLM router's call ([ADR 0006](0006-route-with-a-small-model-as-an-opt-in.md));
- a summary update and merges, made while a slice is built
  ([ADR 0014](0014-summarize-long-conversations-in-layers.md));
- consulted agents, through handoffs;
- in a plan, the planning call, every step, and the final answer
  ([ADR 0011](0011-split-a-request-into-a-plan-on-request.md)).

`Client#chat` returns only text, so none of the usage these calls report
reaches the caller. An app can't log what a message cost, enforce a
budget, or see whether an opt-in feature (`:llm` routing, `summaries:
:llm`, handoffs) costs more than it's worth. A refusal fallback
([ADR 0004](0004-call-the-api-through-the-official-ruby-sdk.md)) can also
answer on another model, billed at that model's rates, and nothing says
so.

## Decision

- **What a call reports.**
  - `Chorus::Usage::Call` records one `Client#chat` call, for one model:
    - `purpose`;
    - `agent`;
    - `model`, the model that actually answered;
    - `input_tokens` and `output_tokens`;
    - `cache_creation_input_tokens` and `cache_read_input_tokens`;
    - `web_search_requests` and `web_fetch_requests`.
  - The tokens of every request the call made (resumes and tool rounds)
    are added up.
  - A call answered partly by a fallback model gives one `Call` per
    model. When a response carries `usage.iterations`, each iteration is
    counted under its own model, and the response's top-level totals,
    which would count the same tokens again, aren't used. Web searches and
    fetches, reported only at the top level, go to the model the response
    names.
- **Purposes.** `Client#chat` takes `purpose:` and `agent:` keywords. The
  callers in Chorus pass:
  - `:agent` for an agent's answer. This covers handoffs, plan steps and
    the planner's final answer, with the agent's name.
  - `:plan` for the planning call, with `agent: :planner`.
  - `:router` for `LLMRouter`.
  - `:summary` and `:merge` for `Summarizer`.

  A call from code outside Chorus that passes neither keyword is recorded
  as `:agent`, with no agent.
- **When a call is recorded.**
  - A call is recorded when it ends, even if it then raises: tokens
    billed for a refusal or a cut-off answer are still reported.
  - A request that fails with an API error reports no usage, so nothing
    is recorded for it.
- **The scope.**
  - `Chorus::Usage.collect { ... }` opens a scope for the block, stored in
    Ruby's fiber storage (`Fiber[]`), and returns its `Chorus::Usage`.
  - `Client` adds every call to the scopes that are open. Nothing else
    changes signature, so a custom agent or router that goes through
    `Chorus::Client` is counted too.
  - Threads started inside a scope inherit it (fiber storage is copied
    into new threads), so #104 can run plan steps in parallel and still
    count them. `Chorus::Usage` is safe to add to from several threads.
  - Scopes nest: a call counts in the scope that's open and in every
    scope around it. An app can then total several messages in one
    request.
- **In the results.**
  - `handle` and `plan` each run inside a scope, and their result gains a
    `usage:` key holding a `Chorus::Usage`.
  - `Chorus::Usage` has `calls`, the totals of every field above,
    `by_model` (each model's totals, to price with) and `to_h`.
- **The callback.**
  - `config.on_usage` (and `Client.new(on_usage:)`), `nil` by default,
    receives each `Usage::Call` as soon as it's recorded. That includes
    calls made for a message that then failed, and calls made outside any
    scope, such as a slice built directly on a `Context`.
  - The clients that `LLMRouter` and `Summarizer` build for themselves
    pick it up from the configuration as well.
  - The callback isn't rescued: an error it raises propagates, as one
    from `on_fallback` does.
- **Tokens only.** Chorus reports no dollar figure. Prices change and
  models are added between releases, so pricing is left to the app,
  which can multiply `by_model` by its own table.

## Alternatives considered

- **A `usage:` key only.** It's the simplest option, but a failed message
  has no result, so the tokens it was billed for could never be
  reported.
- **The callback only.** Results would stay unchanged, but every app
  would have to total each message itself, and work out which calls
  belong to which message.
- **Totals per model only, or one total per message.** Per model is enough
  to price a message, but it can't show what routing or summaries cost
  on their own, and that's what would decide whether those features
  should ever be on by default. A single total mixes Haiku and Opus
  tokens, so it can't even be priced.
- **A built-in price table.** It's convenient, but it's wrong from the
  first price change or new model until the next release. Worth
  revisiting if the API starts reporting cost itself.
- **Pass a collector explicitly** through `Agent#call`, `route`,
  `slice_for` and the rest. Every path would be visible, but every
  signature would change, and custom agents and routers would have to
  pass it along or be left out.
- **A thread-local variable** instead of fiber storage. Threads started
  inside a scope don't inherit it, so parallel plan steps would escape
  their message's usage.

## Consequences

- An app can see what each message cost, call by call, and price it per
  model. The demo can print it.
- **Signatures.** `Client#chat` gains two optional keywords, and the
  results of `handle` and `plan` gain a key. Existing callers keep
  working.
- **Hidden state.** The scope lives in fiber storage, so where usage is
  counted is less visible than with an argument. A call made in a thread
  started *outside* a scope, or in a pool thread that existed before it,
  isn't counted in that scope. Such a call still reaches `on_usage`.
- **What's reported.** Fallbacks are counted from `usage.iterations`,
  which hasn't been seen on a live response yet. If its shape differs from
  what the SDK describes, the fallback model's tokens could be
  misattributed. A request the SDK retried after an error isn't reported.
- **No cost.** Dollars stay the app's job. Without a price table it needs
  `by_model` and current prices to put a figure on a message.
