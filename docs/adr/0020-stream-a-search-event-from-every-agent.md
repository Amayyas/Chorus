# 0020. Stream a search event from every agent working on a message

- **Status:** Accepted
- **Date:** 2026-12-09
- **Issues:** #122

## Context

With a block, `handle` and `plan` stream the answer as
`Chorus::Event::Text` events, plus `:handoff` and `:step` events
([ADR 0018](0018-stream-answers-through-a-block-of-events.md)). When an
agent searches the web
([ADR 0007](0007-search-the-web-with-the-server-side-tool.md)), the
stream goes quiet while the server runs `web_search`, sometimes several
times, with `pause_turn` resumes in between. A UI has nothing to show but
a spinner, where it could show "Searching for …". The quiet is longest
when another agent does the searching: a handoff to `:web`, or a `:web`
step in a plan. ADR 0018 streams nothing from those agents but their
`:handoff` and `:step` events.

`web_search` is the only server tool Chorus sends. In the stream, a call
arrives as a `server_tool_use` block whose query comes in pieces. The
query is complete when the block ends, which is also when the server runs
the search.

The caller's text reaches `Client#chat` through `on_text:`, which
`Agent#call` and `PlannerAgent#answer` pass on. ADR 0018 says callers
ignore event types they don't know, so a new type breaks nobody.

## Decision

- **A new event:** `Chorus::Event::Search` (`:search`, with `query:` and
  `agent:`), yielded once per `web_search` call, as its block ends.
  `agent` is the name of the agent searching.
- **From every agent on the message:** the answering agent, a consulted
  agent and every plan step, whether or not its text is streamed. A
  search event carries no answer text, so the `:text` events joined are
  still the response.
- **A second keyword, next to `on_text:`:**
  - `Client#chat` gains `on_search:`, a callable that receives each
    query (a String), across every round, as `on_text:` does.
  - `Agent#call` passes it on. Nothing released changes.
  - Chorus passes `on_search:` only to an agent whose `call` takes it. A
    custom agent that doesn't yields no search events, and still works.
- **Fallbacks:** a search the declined model made before a refusal
  fallback has already been yielded, and stays yielded, like its text
  (ADR 0018).
- **Sinatra example:** it sends the event as `search`, with no change to
  the code, since it names each event after its type. The README lists
  it.

## Alternatives considered

- **Replace `on_text:` with one `on_event:`** receiving every event type.
  Future types would need no new keyword. But it would break
  `Client#chat(on_text:)` and `Agent#call(on_text:)`, released one
  version ago. Worth revisiting if a third kind of event needs to come up
  from the client.
- **A generic `Chorus::Event::Tool` (`name:`, `input:`)** for every
  server tool. A future tool would need no new type. But Chorus sends no
  other server tool, so the shape would be a guess, and every caller
  would have to read a tool name and an input Hash to show a query.
  Worth revisiting when an agent gains `web_fetch` or code execution.
- **Only the answering agent's searches,** like its text. That's
  simpler, but a handoff to `:web`, or a `:web` step in a longer plan,
  would stay silent, and those are the longest quiet stretches.
- **Yield the event when the block starts.** It would come a moment
  earlier, but without the query, which is what a UI wants to show.

## Consequences

- A UI can show what's being searched for, and by which agent, during
  the longest pauses of a message.
- **Two keywords:** a later event type coming up from the client would
  need a third keyword, or the `on_event:` change above.
- **Events from threads:** search events from parallel plan steps arrive
  from the steps' threads, through the same lock as `:step` events.
- **A search may not run:** a search yielded before a refusal fallback
  may never have run, if the declined model was stopped before it did.
- **Untested live:** like every release since 0.4.0, this is tested only
  against stubs.
