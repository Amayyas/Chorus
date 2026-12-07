# 0007. Add a default web search agent that uses Anthropic's server-side tool

- **Status:** Accepted
- **Date:** 2026-12-07
- **Issues:** #11

## Context

Every Chorus agent answers from the model's training data alone, so "what
changed in Ruby this week?" or "what's the weather in Paris today?" gets a
stale or invented answer. The Messages API offers a server-side
`web_search` tool. Declared in the request, it searches, reads the results
and writes a cited answer, all within one API call, with nothing to execute
on our side. `web_search_20260318` also filters results with code on
Anthropic's servers before they reach the model.

This is the first agent that uses a tool, which raises three questions
`Chorus::Client` has never had to answer:

- **How tools are passed.** `Client#chat` takes a system prompt, messages
  and an output schema, but no tools.
- **Paused turns.** A server-side tool runs a loop on Anthropic's side. If
  the loop hits its iteration limit, the response ends with
  `stop_reason: "pause_turn"`. To continue, the paused response must be sent
  back unchanged as an assistant turn, and the container used for filtering
  must be reused. Today `Client` would treat that response as complete and
  return a half-finished answer.
- **What is recorded.** A searching response interleaves text,
  `server_tool_use` and `web_search_tool_result` blocks, and its text blocks
  carry citations. `Context` stores plain strings, and since API version
  2026-10-21 a text block with citations in a `user` turn is a 400.

## Decision

- **A default agent.** `Chorus::Agents::WebSearchAgent`, named `:web`,
  joins `:coder` and `:research` in every default `Orchestrator`. It
  declares `{type: "web_search_20260318", name: "web_search", max_uses: 5}`.
  `max_searches:` changes the cap, which bounds the cost of a single message.
  Its system prompt asks for the sources' URLs in the answer text, because
  citations themselves aren't kept (see below).
- **Routing.**
  - The keyword `Router` gets `WEB_KEYWORDS`: words about *time* that
    signal a need for current information, such as `latest`, `news`,
    `today` and `recently`. Topic words like `weather` or `price` are left
    out, because they also appear in timeless questions ("weather vs.
    climate", "price elasticity"). The LLM router can tell those apart.
    Coding keywords are checked first, so no message that went to `:coder`
    before changes agent. Only messages that went to `:research` can move
    to `:web`.
  - `LLMRouter` (ADR 0006) picks it from its `DESCRIPTION`, like any agent.
- **`Client#chat(tools:)`** passes tool definitions through unchanged.
  `Agent` gains an optional `tools`, which `Agent#call` sends only when it
  is set.
- **`Client` resumes paused turns itself.** On `pause_turn`, it appends the
  response's content unchanged as an assistant turn and sends the request
  again, along with the last container id it received. It does this up to
  `MAX_RESUMES` (5) times, then raises `TruncatedResponseError` with
  `stop_reason: "pause_turn"`. The answer is the text of every response in
  the chain, joined in order. The stop reason that counts is the last one,
  so a refusal or a cut-off answer is still raised after a resume. Callers
  never see a pause.
- **Only the answer's text is recorded.** `Client` returns the text blocks
  joined, as it has since #8. The search results and citation objects are
  dropped, so `Context` stays plain strings and replaying a turn can't hit
  the citations 400.

## Alternatives considered

- **Make it opt-in.** This would change nothing for existing users. But the
  default setup would still invent answers to time-sensitive questions,
  which is the gap #11 exists to close. Routing it by keyword keeps the
  change narrow: only messages that ask for current information, and that
  have no coding word, move.
- **Raise on `pause_turn`.** Simpler, but a long search would fail instead
  of finishing, and resuming is mechanical, as the API documents it.
- **Keep the citations.** Return structured citations or store the raw
  blocks in `Context`. This keeps the sources as data, but changes what
  `chat` returns and what `Context` stores. It also brings back the
  citations-in-user-turn 400 whenever a turn is replayed. Asking the model
  to put URLs in its text keeps the sources visible and the interfaces
  unchanged. Worth revisiting if callers need sources as data.
- **Run the search ourselves** (a client-side tool backed by a search API).
  That needs a search provider, an API key and a tool loop in Chorus, all
  of which the server-side tool already provides.
- **Add `web_fetch` too.** It reads a given URL. No agent needs it yet,
  `web_search` alone answers the questions in #11, and every tool adds
  cost. Easy to add later with the same `tools:` plumbing.

## Consequences

- The default setup can answer questions about current events, prices and
  similar, with sources.
- **Cost:** a message routed to `:web` can run up to 5 searches, at $10 per
  1,000, plus the search results as input tokens. That is much more than a
  `:research` answer. Only messages routed to `:web` pay it, and
  `max_searches:` lowers the cap.
- **Behaviour change:** a message with a web keyword and no coding keyword
  ("what's the latest news on…") now goes to `:web` instead of `:research`.
- **Requirements:**
  - `web_search_20260318` needs Claude 4.6 or later, so a client
    configured for an older model (e.g. Claude Haiku 4.5) gets a 400 on
    `:web` messages.
  - An organization admin can turn web search off in the Console. The tool
    then returns an error result, and the model answers without searching,
    with no exception.
- `Client#chat(tools:)` and the resume loop are reusable by any later
  tool-using agent (#10, #12). Client-side tools, which need Chorus to run
  code and send results back, are not covered. That is a bigger loop and
  would need its own decision.
- Like the router (ADR 0006), it needs a live test before release: the
  request, a real `pause_turn` resume, and the quality of the answers.
