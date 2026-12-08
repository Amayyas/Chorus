# 0012. Let an agent consult another agent partway through its answer, through a tool, as an opt-in

- **Status:** Accepted
- **Date:** 2026-12-08
- **Issues:** #17

## Context

Each message given to `Orchestrator#handle` is answered by one agent, from
start to finish. A plan ([ADR 0011](0011-split-a-request-into-a-plan-on-request.md))
splits a request across agents, but only up front, and only when the
caller asks for one. An agent can't ask for help once it has started:
- the research agent, explaining an algorithm, can't ask the coder for a
  working snippet;
- the coder, asked to use a library, can't ask the web agent for its
  current API.

It only finds out it needs another agent in the middle of its answer.

The Messages API's own way for a model to ask for something mid-answer is
tool use. The model calls a tool, stops with `stop_reason: "tool_use"`, and
continues once it's sent the tool's result. `Chorus::Client` resumes
`pause_turn` today, but it doesn't handle client tools: a `tool_use` block
would be ignored.

## Decision

- **Opt-in.** `config.handoffs = true`, or `Orchestrator.new(handoffs:
  true)`, turns handoffs on. Off is the default, and then every request is
  exactly what it is today.
- **A client tool, `ask_agent`.** With handoffs on, `handle` gives the
  agent answering the message one extra tool:
  - `ask_agent(agent, task)`.
  - Its description lists the other agents and their descriptions.
  - Its input schema limits `agent` to the orchestrator's other agents, so
    an agent can't consult itself.
  - It is `strict`, so the API guarantees the input matches the schema.
- **Consult and continue.**
  - When the model calls `ask_agent`, Chorus runs the named agent and sends
    its answer back as the tool's result, and the first agent carries on.
  - The first agent writes the reply, and every piece of text it writes
    across those calls is kept, as with `pause_turn`.
  - The consulted agent's answer reaches the user only through it.
- **What the consulted agent sees.** It sees its usual view of the
  conversation (`slice_from` or `slice_for`), built for a task that holds:
  - the user's message, in `<request>`;
  - the task it was handed, in `<task>`.

  This is the same shape as a plan step.
- **One level, at most 3 per turn.**
  - The consulted agent is called without `ask_agent`, so it can't consult
    anyone in turn. That rules out loops between agents.
  - After 3 handoffs in one turn, `ask_agent` returns an error result
    ("no more handoffs in this turn; answer with what you have") instead of
    running an agent.
  - `Client` stops after 10 tool rounds in one call, as a safety net, and
    raises `TruncatedResponseError` with `stop_reason: "tool_use"`.
- **The Client runs the tool loop.**
  - `Client#chat` takes a `tool_handler:`, a callable given each client
    tool call's name and input, which returns the result text.
  - On `stop_reason: :tool_use`, the Client sends the assistant content
    back unchanged, then one `tool_result` for each `tool_use` block, and
    calls again.
  - `Agent#call` passes extra tools and the handler through.
  - A custom agent object whose `call` takes only the slice gets no
    handoff tool, and is answered as today.
- **Failures.** If the consulted agent's call fails, the error is raised,
  the whole turn fails, and nothing is recorded, as with `handle` and
  `plan`.
- **Recording and return value.**
  - One exchange is recorded, as today: the user's message and the first
    agent's reply, tagged with the first agent's name.
  - Handoffs aren't recorded. Their tasks are an agent's words, not the
    user's.
  - With handoffs on, `handle` also returns `handoffs: [{agent:, task:,
    response:}, …]`, empty when there were none.
- **Scope.** Only `handle` offers the tool. Plan steps don't: a plan already
  decides up front which agents work on a request.

## Alternatives considered

- **A marker in the text** ("HANDOFF coder: …"). It needs no Client
  change, but the model can format it wrongly or mention it in passing, and
  the text before the marker would have to be stitched to the rest.
- **Structured output for every answer**, `{answer, handoff}`. It's
  reliable to parse, but citations and structured outputs can't be combined,
  so the web agent couldn't take part, and every answer would become JSON.
- **Transfer instead of consult.** The first agent would stop, and the
  second agent's answer would be the reply. That's simpler, but it's close
  to what the router already does, and the first agent couldn't combine the
  answer with its own work.
- **Give the consulted agent only the task.** That's cheaper, but the task
  then has to restate everything, and the agent loses its own history.
- **On by default.** Every agent call would carry the tool definition and
  its tokens, and models may hand off more than needed. That's worth
  revisiting once handoffs have run on real traffic.
- **Nested handoffs**, where a consulted agent can consult in turn. That's
  more capable, but it opens loops (coder → research → coder) and makes the
  cost of one message hard to predict.
- **Send a failed consultation back as an error result**, so the first
  agent can still answer. That's more forgiving, but a refusal or a
  cut-off answer would then be hidden inside a reply that looks normal.
  Raising it matches `handle` and `plan`.

## Consequences

- With handoffs on, an agent can bring in another one exactly when it
  needs it, and the user gets one reply.
- **Cost:** with handoffs on, every agent call carries the tool definition.
  Each handoff adds two calls: one for the consulted agent, and one for the
  first agent to continue with the result. That is at most 6 more calls
  per turn, all one after another.
- **Behaviour:** with handoffs off, nothing changes. With them on, `handle`
  returns one more key, `handoffs:`, and the reply can contain text the
  first agent wrote before and after consulting.
- `Client#chat` gains a client tool loop (`tool_handler:`). Any client
  tool can use it, not only handoffs.
- The consulted agent's work is visible later only through the reply. It
  isn't part of that agent's own history.
- Handoffs, plans and routing are now three ways to pick agents: per
  message by a router, up front by the planner, and mid-answer by the
  agent itself.
