# 0018. Stream answers as they're written, through a block that receives events

- **Status:** Accepted
- **Date:** 2026-12-09
- **Issues:** #101

## Context

`Orchestrator#handle` and `#plan` return only once the whole answer is
written. On Claude Opus 5.5, a long answer from the coder or the writer
can take tens of seconds, and a chat UI has nothing to show until then.
A handoff ([ADR 0012](0012-let-an-agent-consult-another-through-a-tool.md))
or a plan ([ADR 0016](0016-run-independent-plan-steps-in-parallel.md))
adds whole agent calls to that wait.

Every request goes through `Chorus::Client::Completion`. That loop
resumes a turn a server tool paused (`pause_turn`,
[ADR 0007](0007-search-the-web-with-the-server-side-tool.md)) and sends
client tool results back (`ask_agent`). Each round is a separate
`messages.create` call, and the returned text joins the text of every
round. Streaming has to fit into that loop.

Three facts about the API and the SDK shape the decision:
- **Streaming in the SDK.** The Ruby SDK streams through
  `client.beta.messages.stream`, which takes the same parameters as
  `create`, the fallback beta included. It yields events as they arrive
  and builds the same message `create` returns (`accumulated_message`).
- **Retries.** The SDK retries a failed request only before the stream
  opens. An error partway through a stream is raised, never retried, so
  no text is ever sent twice.
- **Refusal fallbacks.** With server-side fallbacks (`fallbacks:
  :default`), a model that refuses partway through a stream keeps its
  partial output. A `fallback` block marks the switch, and the fallback
  model continues from the partial's text, so text already streamed is
  never withdrawn. A non-streaming request instead drops the refused
  partial from the response. The SDK refuses non-streaming requests it
  expects to take over 10 minutes, which is why `DEFAULT_MAX_TOKENS` is
  16,000.

[ADR 0005](0005-record-each-exchange-atomically.md) still applies: an
exchange is recorded only once the answer is complete, and a failed
call records nothing.

## Decision

- **A block on `handle` and `plan`.**
  - `handle(message) { |event| ... }` and `plan(message) { |event| ... }`
    yield events while the message is handled. They still return the
    same Hash once it's done.
  - Without a block, the return value and what is recorded are
    unchanged.
- **Events.**
  - Each event is a `Data` object under `Chorus::Event`, with a `type`:
    - `:text` (`Chorus::Event::Text`, `text:`): the next fragment of the
      answer.
    - `:handoff` (`Chorus::Event::Handoff`, `agent:`, `task:`): the
      answering agent is consulting another agent. Its text resumes once
      that agent has answered.
    - `:step` (`Chorus::Event::Step`, `number:`, `agent:`, `task:`,
      `status:`): a plan step has `:started` or `:finished`. `number` is
      counted from 1, as in the plan.
  - Later versions may add event types. Callers ignore types they don't
    know, and the README says so.
- **The streamed text is the response.**
  - The `:text` events of one message, joined in order, equal the
    `response` that is returned and recorded.
  - Only the answer is streamed:
    - in `handle`, the answering agent's text, across every `pause_turn`
      resume and every handoff round;
    - in `plan`, the planner's final answer, or the single step's answer
      for a one-step plan.
  - These calls stream no text:
    - routing (`LLMRouter`);
    - summaries;
    - the plan's JSON;
    - consulted agents;
    - the steps of a plan with more than one step.
  - Thinking is never streamed.
  - A custom agent whose `call` takes no `on_text:` keyword still
    works: its whole answer arrives as one `:text` event when it
    returns.
- **The Client always streams.**
  - `Client#chat` always calls `beta.messages.stream`, whether or not a
    caller asked for a stream.
  - `chat` gains an `on_text:` callable that receives text deltas.
    `Agent#call` passes it through.
  - The rest of `chat` stays the same:
    - it returns the full text;
    - stop reasons and errors are checked the same way;
    - SDK errors, including one raised partway through a stream, are
      translated into `Chorus::APIError`;
    - usage is reported for each response.
- **Fallbacks while streaming.**
  - The answer keeps a refused model's partial text, followed by the
    fallback model's continuation, exactly as it was streamed.
  - When `Completion` sends a response back to continue a turn, it
    follows the API's rule for content before the last `fallback`
    block:
    - it drops thinking, redacted thinking and `tool_use` blocks, and
      any `server_tool_use` block without its result;
    - it keeps the `fallback` block where it was.
- **Errors partway through.**
  - Chorus doesn't retry a stream that fails after text was sent.
  - `handle` and `plan` raise as they do today, and nothing is recorded.
    The caller should discard what it showed, and the README says so.
- **The block's thread.**
  - Events from plan steps come from the steps' threads. Chorus
    serializes them, so the block never runs twice at the same time.
  - An exception raised in the block, for example when the client has
    disconnected, fails the message like any other error, and nothing is
    recorded.
- **Example.** The Sinatra example gains an endpoint that streams an
  answer as server-sent events.

## Alternatives considered

- **A separate `stream` method returning an Enumerator.** It suits Rack
  bodies, but it adds a second entry point for both `handle` and `plan`,
  and the final Hash then needs another way out. A block gives the same
  thing through the existing methods, and an Enumerator can be built on
  top of it.
- **An `on_text:` keyword on `handle`.** That matches `on_usage`, but a
  block is the usual way to receive values as they arrive in Ruby, and
  it reads more naturally at the call site.
- **Text only.** Yielding plain Strings is simpler, but a handoff or a
  plan step can be silent for 30 seconds or more. Adding events later
  would change what the block receives, which would break callers.
- **Streaming every plan step's text.** Parallel steps would interleave,
  and the streamed text would no longer be the response, so callers would
  have to sort the fragments by step. Worth revisiting if a UI wants to
  show the steps' work as it happens.
- **Streaming only when a caller asks.** Non-streaming callers would keep
  today's fallback behaviour exactly. But `Completion` would need two
  paths, each tested, and long answers would still risk timing out.
- **Retrying a stream that fails partway through.** The caller would
  receive text twice, or Chorus would have to hold back text until the
  answer is complete, which defeats the purpose.

## Consequences

- A chat UI can show an answer as it's written, and can show what Chorus
  is doing during a handoff or a plan.
- **Behaviour change for every caller.**
  - After a model refuses partway through and a fallback takes over, the
    answer now includes the refused model's partial text, even without a
    block.
  - This affects only `fallbacks: true` clients. It is rare, but it
    changes what gets recorded.
- **Usage.** A stream that fails partway through doesn't return its
  final message, so the usage of that last response isn't reported. The
  responses before it still are.
- **Limits.** `DEFAULT_MAX_TOKENS` could now go above 16,000, because a
  stream doesn't hit the SDK's 10-minute check. That is left for a later
  change.
- **Specs.** Every `Client` spec stubs a stream (server-sent events)
  instead of a JSON response, so the specs need a helper that builds SSE
  bodies.
- **Untested live.** Like every release since 0.4.0, streaming is tested
  only against stubs until someone runs it against the API.
