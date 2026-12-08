# 0016. Run independent plan steps in parallel, each seeing only the steps it needs

- **Status:** Accepted
- **Date:** 2026-12-08
- **Issues:** #104
- **Supersedes:** [ADR 0011](0011-split-a-request-into-a-plan-on-request.md)

## Context

`Orchestrator#plan` ([ADR 0011](0011-split-a-request-into-a-plan-on-request.md))
runs its steps one after another, and each step sees the full results of
every step before it. Many plans have steps that don't need each other.
"Find today's EUR/USD rate, write a converter class, then a release note
using both": the rate and the class could be worked on at the same time.
Run in order, the user waits for the sum of the steps' times when they
could wait for the longest. A plan has up to 5 steps, each a full agent
call on Claude Opus 5.5, so this is often most of the plan's time.

ADR 0011 left parallel steps out because the plan didn't say which steps
depend on which. Two things now make them easier:
- Agents, the `Context` and the layered summary are safe to share across
  threads ([ADR 0005](0005-record-each-exchange-atomically.md),
  [ADR 0014](0014-summarize-long-conversations-in-layers.md)).
- Usage scopes reach threads started inside them
  ([ADR 0015](0015-report-the-tokens-each-message-used.md)), so steps run
  in parallel are still counted in the plan's `usage:`.

## Decision

- **These parts of ADR 0011 still hold:**
  - plans are explicit, through `plan`;
  - the planner isn't a routed agent;
  - there are at most `max_steps` steps;
  - each step gets its agent's usual view of the conversation, plus a task
    built from the request;
  - the planner writes the answer, unless the plan has a single step;
  - one exchange is recorded, and nothing is recorded if any call fails.
- **Each step lists the steps it needs.**
  - The plan's JSON gains a required `after` on each step: the numbers,
    counted from 1, of the earlier steps whose results it needs. An empty
    list means it needs none.
  - The schema limits `after` to an array of integers. Chorus checks that
    every number names an earlier step. Anything else, such as a number
    of 0, the step itself or a later step, raises `Chorus::PlanningError`,
    and no step runs.
  - Allowing only earlier steps rules out cycles.
  - The planner's system prompt explains `after`. It says that steps
    without a dependency between them run at the same time, and that a
    step sees only the results it lists.
- **A step sees only what it needs.**
  - Its task holds the request in `<request>`, then the results of the
    steps it listed in `<earlier_steps>`, numbered as in the plan, then
    its own task in `<task>`.
  - The same plan therefore always gives a step the same input, however
    the timing falls. A step with an empty `after` gets no
    `<earlier_steps>`.
- **Steps run as soon as they can.**
  - Every step whose listed steps are done starts at once, in its own
    thread, and the plan waits for each one to finish before starting the
    steps that need it.
  - A plan in which each step needs the one before it runs in order, as
    in ADR 0011.
  - There is no limit beyond `max_steps`: at most 5 calls run at once, by
    default.
  - The planner's answer is written once every step is done.
- **Results stay in plan order.**
  - `steps` in the result lists every step in the order the plan gave
    them, whatever order they finished in.
  - Each step gains its `after`: `{agent:, task:, after:, response:}`.
- **On failure.**
  - When a step raises, the steps already running finish, since Ruby
    can't safely stop a thread in the middle of a request, and no new step
    starts.
  - The first error is then raised to the caller, and nothing is recorded.
  - The calls already made, the failed one included, still reach
    `on_usage`.
- **On by default.** There's no setting: every plan runs this way.

## Alternatives considered

- **Stages**, where each stage's steps run together and wait for the whole
  previous stage. That's simpler to describe, but a step would wait for
  steps it doesn't need, and the planner would have to group steps by
  hand.
- **Show a step every result finished so far**, as ADR 0011 did. No step
  would have to list what it needs. But with steps running at the same
  time, a step's input would depend on which other step happened to
  finish first, so the same plan could behave differently from run to
  run.
- **Answer from the steps that succeeded**, skipping a failed step and
  every step that needs it. More plans would produce an answer, but a
  partial answer can mislead, and today's rule that a failed call fails
  the turn is simpler to reason about. Worth revisiting if plans fail
  often on real traffic.
- **Stop the other steps at the first failure.** That would save their
  calls, but killing a thread in the middle of an HTTP request can leave
  the connection, the SDK or a lock in a broken state.
- **Opt-in.** Calling `plan(message, parallel: true)` would keep today's
  behaviour by default. But a plan that needs every step in order already
  runs in order, so the only change for those plans is the new `after`
  field. An opt-in would mean keeping two ways of running a plan.
- **A limit on concurrent steps.** It isn't needed while plans have at most
  5 steps. If `max_steps` is raised a lot, rate limits (429) make one
  worth adding.

## Consequences

- A plan whose steps don't depend on each other takes about as long as its
  slowest step, rather than the sum of all of them.
- **Planner output:** the planning call's JSON is a little longer, and
  the model can get dependencies wrong. If it leaves out a step it needs,
  that step works without the missing result. If it lists one it doesn't
  need, the step just waits longer.
- **Behaviour change:** a step that used to see every earlier result now
  sees only those it lists. A plan that relied on a step seeing a result
  it didn't list has to list it.
- **Rate limits:** up to 5 calls start at once, so a plan can hit them
  sooner. The client's retries and backoff still apply to each call.
- **Results:** `steps` entries gain `after`. Callers that compare a step
  with `==` need the new key.
- **Usage:** calls made in step threads are counted in the plan's
  `usage:`, in the order they finish.
