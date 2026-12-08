# 0011. Split a request into steps for several agents, when the caller asks for a plan

- **Status:** Superseded by [0016](0016-run-independent-plan-steps-in-parallel.md)
- **Date:** 2026-12-08
- **Issues:** #12

## Context

`Orchestrator#handle` gives each message to exactly one agent, which
answers it from start to finish. Some requests need more than one agent:
- "Find out how the Luhn checksum works, then write a Ruby function for it."
  This needs research, then the coder.
- "What changed in the latest Rails release, and how do I upgrade my app?"
  This needs a web search, then the coder.

Today the router picks one of them, and the other half of the request is
answered badly or not at all.

Handing work from one agent to another during an answer (#17) is the
general fix, but it needs a way for an agent to signal a handoff in the
middle of its reply. A planner is a smaller first step. Before any agent
answers, it splits the request into steps and names an agent for each.
Chorus then runs the steps in order, and the planner writes the answer from
their results.

Two pieces already exist:
- `Client#chat(output_schema:)` returns JSON that matches a schema
  (`LLMRouter`, [ADR 0006](0006-route-with-a-small-model-as-an-opt-in.md)).
- Agents can build their own view of the conversation (`Agent#slice_from`,
  [ADR 0009](0009-let-a-memory-agent-read-the-transcript.md)).

## Decision

- **Plans are explicit.** `Orchestrator#plan(message)` is new. `handle` and
  both routers are unchanged, so no message is ever split unless the caller
  asks. A plan costs several calls, and the caller should choose to pay that.
- **It returns** `{agent: :planner, response:, steps: [{agent:, task:,
  response:}, …]}`, the same shape as `handle` plus the steps.
- **The planner is not a routed agent.**
  - `Chorus::Agents::PlannerAgent` is held by the orchestrator, outside its
    agents, so no router can pick it.
  - By default the orchestrator builds one over its own agents, from their
    descriptions, as it does for `LLMRouter`. `planner:` takes your own.
- **One call plans the steps.**
  - The planner sees its usual slice of the conversation (`slice_for`), so
    it can plan around what was said before. Its system prompt lists the
    agents it can use, with their descriptions.
  - It answers with JSON: `{"steps": [{"agent": "research", "task": "…"},
    …]}`. A JSON schema limits `agent` to the orchestrator's agent names.
  - Each `task` must make sense on its own, because the agent that handles
    it doesn't see the plan.
- **At most `max_steps` steps** (default **5**).
  - Structured outputs can't limit an array's length, so Chorus checks it
    after the call.
  - A plan with no steps or too many raises `Chorus::PlanningError`, as
    does an answer that isn't valid JSON or names an unknown agent. Nothing
    is recorded and no step runs.
- **Steps run in order, each with its usual view plus the earlier results.**
  - Each step's agent gets the slice it would get for a normal message
    (`slice_from` or `slice_for`), built for a task that holds:
    - the original request, in `<request>`;
    - the full results of the earlier steps, in `<earlier_steps>`;
    - its own task, in `<task>`.
  - That way "research X, then write code for it" works: the coder sees
    the research. Each agent also keeps what it normally sees of the
    conversation.
- **The planner writes the answer.**
  - After the last step, a second planner call gets the original request
    and every step's task and result, and writes one answer to the request.
  - A one-step plan skips this call: that step's result is the answer.
- **One exchange is recorded.**
  - After the plan finishes, the conversation records the user's message and
    the planner's answer, tagged `:planner`, in one atomic call, as `handle`
    does ([ADR 0005](0005-record-each-exchange-atomically.md)).
  - The steps aren't recorded. Their tasks are the planner's words, not the
    user's, and recording them as user messages would put words in the
    user's mouth in every later slice and transcript.
  - If any call fails, the error is raised and nothing is recorded, as with
    `handle`.

## Alternatives considered

- **Route some messages to the planner automatically**, through keywords
  ("plan", "step by step") or `LLMRouter`. Keywords misfire, and one
  message would then cost up to seven calls without the caller expecting
  it. Worth revisiting once plans have been tried on real traffic. Letting
  `LLMRouter` choose `:planner` is the natural next step.
- **Send each step through the router.** That works with any router, but
  the keyword router would misroute steps that the planner, not the user,
  wrote. The planner knows why it wrote each step, so it names the agent in
  the same call.
- **Give each step only the request and the earlier steps**, without the
  conversation. That's cheaper and self-contained, but then a plan can't
  build on anything said before it.
- **Give each step only its usual slice.** Then steps can't use each
  other's results, and that's the point of a plan.
- **Join the step results instead of writing an answer.** That saves a
  call, but the reply is long and repeats itself.
- **Return the last step's result.** That's the cheapest option, but only as
  good as the plan's last step.
- **Record every step as an exchange.** Each agent would then remember its
  part of the plan. But the step tasks would appear as user messages, and
  one plan would add up to five exchanges to the history.
- **Run independent steps in parallel.** That's faster, but the plan would
  need to say which steps depend on which. Sequential is enough for a first
  version.

## Consequences

- A caller can answer requests that need several agents, with one call to
  `plan`.
- **Cost:** a plan makes one planning call, one call per step (up to 5), and
  one call to write the answer: up to 7 calls on Claude Opus 5.5, by
  default. Later steps grow too, as they carry the earlier results in full.
  `max_steps:` lowers the ceiling.
- **Latency:** the calls run one after another, so a plan takes several
  times as long as `handle`.
- Follow-up messages see the plan only through its recorded answer. The
  coder doesn't remember the code it wrote in step 2, except as far as the
  answer repeats it. The reviewer reviews the plan's answer, and the memory
  agent sees it like any other answer.
- `Chorus::PlanningError` is new, and is raised to the caller, unlike
  `RoutingError`. There is no sensible fallback for a plan, and the caller
  can still call `handle` instead.
- #17 (handoff during an answer) can reuse what plans add: running several
  agents in one turn, and passing one agent's results on to another.
