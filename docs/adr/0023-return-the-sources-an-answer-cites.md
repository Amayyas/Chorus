# 0023. Return the sources an answer cites

- **Status:** Accepted
- **Date:** 2026-12-17
- **Issues:** #141

## Context

The web agent's sources exist only as URLs it's asked to write into its
answer ([ADR 0007](0007-search-the-web-with-the-server-side-tool.md)). A
chat UI that wants proper citation links, a title and URL per source, has
to pull them out of the text. ADR 0007 kept sources out of the data on
purpose, and left this to revisit "if callers need sources as data".

The data is in every response that searched. Each `web_search_tool_result`
block lists the results with their `url` and `title`. A text block that
relies on one carries `citations`, each a `web_search_result_location`
with the result's `url`, `title` and the `cited_text`.

ADR 0007's reason still holds: the raw blocks can't be stored and replayed,
because a text block with citations in a `user` turn is a 400.

## Decision

- **`sources:` in the result** of `handle` and `plan`, next to `response:`
  and `usage:`: an Array of `{url:, title:, agent:}` Hashes. `title` may be
  nil. Always there, empty when nothing was cited. No event while
  streaming: a UI gets them once the message is done.
- **Only cited sources:** the results the answer's citations point at,
  what the model relied on, not every result its searches returned.
  Duplicates are removed by URL, keeping the first.
- **Every agent's, tagged:** the answering agent's, an agent it consulted
  through a handoff, and every plan step's, each with the `agent` whose
  answer cited it. Plan steps' sources come in the plan's step order, not
  the order their threads finished, then the planner's own, so the list
  is the same however the threads ran.
- **Through the client:** `Client#chat` takes an `on_source:` callback,
  like `on_search:` ([ADR 0020](0020-stream-a-search-event-from-every-agent.md)).
  Once the call has answered, it's given each cited source's `url` and
  `title`, from every request of the call, in order. A call that raises
  gives none. `Agent#call` passes it on. An agent object whose `call`
  doesn't take `on_source:` still works, and gives no sources.
- **Not stored:** nothing about sources goes into `Context` or the stores,
  and a replayed turn is still plain text. A message that raises returns
  no result, so no sources.
- **The web agent still writes its sources' URLs in its answer,** so a
  caller that ignores `sources:` loses nothing.

## Alternatives considered

- **A `:source` event while streaming,** alone or with the result. A UI
  could show sources as they arrive, but every caller with a block would
  see a new event type, and a caller without one would get nothing from
  events alone. It can be added later on top of `on_source:`.
- **Every search result,** cited or not, or with a `cited` flag. That's
  what was looked at, not what was used, and can be dozens of URLs per
  message.
- **Only the answering agent's sources.** In `plan` the planner never
  searches, so a plan would usually return none, though its steps did.
- **Store the raw blocks in `Context`.** Rejected again for ADR 0007's
  reason: a replayed turn with citations is a 400.

## Consequences

- A chat UI can show citation links without parsing the answer.
- `handle` and `plan` results gain a key; callers that pass the result
  on as JSON send it too.
- An answer the model wrote without citations gives no sources, even if
  it searched.
- **Untested live:** like every release since 0.4.0, this is tested only
  against stubs, and how often the model cites in practice is unknown.
