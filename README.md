# Chorus

[![CI](https://github.com/Amayyas/Chorus/actions/workflows/ci.yml/badge.svg)](https://github.com/Amayyas/Chorus/actions/workflows/ci.yml)
[![Gem Version](https://badge.fury.io/rb/chorus-llm.svg)](https://rubygems.org/gems/chorus-llm)
[![codecov](https://codecov.io/gh/Amayyas/Chorus/branch/main/graph/badge.svg)](https://codecov.io/gh/Amayyas/Chorus)

Chorus is a Ruby framework for orchestrating multiple specialized LLM agents.

## The problem

Most multi-agent frameworks replay the entire conversation history to every
agent on every call. It works, but it wastes tokens (money and latency) and
pollutes each agent's context with exchanges that aren't relevant to it.

Chorus takes a different approach: a **router** dynamically decides which
agent should handle a message, and a **shared context** hands that agent only
a **relevant slice** of the history:

- the current message (the task at hand),
- its own past exchanges (role-based continuity of memory),
- a short summary of what other agents have been doing (visibility without pollution).

## Installation

Add this line to your Gemfile:

```ruby
gem "chorus-llm"
```

Then `bundle install`. The library loads via `require "chorus"`:

```ruby
require "chorus"
```

To work on this repo:

```bash
bundle install
```

Chorus needs an Anthropic API key to make real calls (the test suite never
makes network calls):

```bash
export ANTHROPIC_API_KEY="sk-ant-..."
```

> **Not tested against the real API:** no version from 0.4.0 on has been run
> against it, only against simulated responses. If you have a key, you can
> [run the live test](#against-the-real-api) and
> [report](https://github.com/Amayyas/Chorus/issues/136) what it finds.

## Minimal usage example

```ruby
require "chorus"

orchestrator = Chorus::Orchestrator.new

result = orchestrator.handle("There's a bug in my sort function")
# => { agent: :coder, response: "...", sources: [], usage: #<Chorus::Usage ...> }

result = orchestrator.handle("What is the capital of France?")
# => { agent: :research, response: "...", sources: [], usage: #<Chorus::Usage ...> }

result = orchestrator.handle("What's the latest news on the Mars mission?")
# => { agent: :web, response: "... (with source URLs)",
#      sources: [{ url: "https://...", title: "...", agent: :web }], usage: #<Chorus::Usage ...> }
```

Under the hood, on every call:

1. The router picks the agent (`:coder`, `:research`, `:writer`, `:web`,
   `:memory` or `:reviewer`): by keywords in the
   message (`Chorus::Router`, the default), or by asking a small model if
   you opt in (`Chorus::LLMRouter`, see
   [Routing with a model](#routing-with-a-model)).
2. `Chorus::Context#slice_for` builds the relevant context slice for that
   agent. Two agents read something else instead: the memory agent reads a
   transcript of the conversation (see
   [Asking about the conversation](#asking-about-the-conversation)), and
   the reviewer reads the previous answer in full (see
   [Asking for a review](#asking-for-a-review)).
3. The agent (`Chorus::Agents::CoderAgent`, `ResearchAgent`,
   `WriterAgent`, `WebSearchAgent`, `MemoryAgent` or `ReviewerAgent`) sends
   that slice to the Anthropic API via `Chorus::Client`.
4. The response is recorded in `Chorus::Context`, tagged with the name of the
   agent that produced it.

The slice stays bounded however long the conversation runs: an agent sees
its own last 5 exchanges in full, and anything older, along with what other
agents worked on, appears only as a short list of topics (at most 10 per
list). Both limits can be changed (see [Configuration](#configuration)).
Those topic lists can be replaced by summaries written by a small model
(see [Summarizing with a model](#summarizing-with-a-model)).

### Configuration

By default every agent talks to **Claude Opus 5.5** (`claude-opus-5-5`) at
`medium` effort, through Anthropic API version `2026-10-21`. Set app-wide
defaults once, at boot (in Rails, an initializer):

```ruby
Chorus.configure do |config|
  config.model = "claude-sonnet-5-5"
  config.effort = "high"
  config.max_retries = 4
  config.max_own_turns = 10
  config.max_summary_subjects = 20
end

orchestrator = Chorus::Orchestrator.new # uses the settings above
```

Every `Chorus::Client` and `Chorus::Context` reads these when it's created.
An argument passed to `.new` always wins, so one orchestrator can differ
from the rest:

```ruby
client = Chorus::Client.new(model: "claude-opus-5-5", effort: "max")
context = Chorus::Context.new(max_own_turns: 3)
orchestrator = Chorus::Orchestrator.new(client: client, context: context)
```

Changing the configuration later doesn't affect objects that already exist.
`Chorus.reset_configuration!` restores the built-in defaults, which is
useful in tests. The settings:

- `api_key` (default `nil`): your Anthropic API key. When `nil`, the SDK
  looks for credentials itself (see below).
- `model` (default `"claude-opus-5-5"`).
- `effort` (default `"medium"`): how much the model thinks before
  answering, one of `"low"`, `"medium"`, `"high"`, `"xhigh"` or `"max"`.
  Use `nil` for a model that doesn't accept it.
- `max_tokens` (default `64_000`): the most tokens an agent's answer may
  use, its thinking included. It's a ceiling, not a target: an answer that
  fits costs the same whatever the ceiling, and only an answer that would
  have been cut off can cost more. Routing, summaries and the plan's list
  of steps keep their own small limits. Lower it to cap what one runaway
  answer can cost, at the risk of `Chorus::TruncatedResponseError`, or
  for a model with a lower output limit. `16_000` was the default before
  0.21.0. [ADR 0019](docs/adr/0019-give-agent-answers-a-64k-token-ceiling.md)
  explains the choice.
- `fallbacks` (default `true`) lets the API re-run a request that a safety
  classifier declined on another recommended model, in the same call. The
  answer may then come from that model. Use `false` to always get the
  configured model.
- `max_retries` (default `2`) and `timeout` (seconds per attempt, default
  `600`): rate limits (429), overloads (529), server errors and dropped
  connections are retried with exponential backoff before an error is raised,
  even partway through an answer, until any of it has reached you (see
  [When a call fails](#when-a-call-fails)).
- `max_own_turns` (default `5`) and `max_summary_subjects` (default `10`):
  the context limits described above.
- `router` (default `:keyword`): `:llm` routes each message with a small
  model instead (see below).
- `store` (default `nil`): where conversations are saved (see
  [Saving conversations](#saving-conversations)).
- `summaries` (default `:subjects`): `:llm` replaces the topic lists in
  each slice with layered summaries written by a small model (see
  [Summarizing with a model](#summarizing-with-a-model)).
- `handoffs` (default `false`): `true` lets the agent answering a message
  consult another agent partway through (see
  [Letting agents consult each other](#letting-agents-consult-each-other)).
- `on_usage` (default `nil`): receives what each API call used, as it ends
  (see [Counting tokens](#counting-tokens)).

Calls go through Anthropic's official Ruby SDK (the `anthropic` gem), so
credentials can also come from `ANTHROPIC_AUTH_TOKEN` or an `ant auth login`
profile, not only `ANTHROPIC_API_KEY`.

### Saving conversations

By default a conversation lives in its `Context`'s memory and is gone when
the process exits. To keep it, configure a store and give each
conversation an id:

```ruby
Chorus.configure do |config|
  config.store = Chorus::Stores::FileStore.new("conversations")
end

orchestrator = Chorus::Orchestrator.new(conversation_id: "6f1c2e0a")
orchestrator.handle("There's a bug in my sort function")

# Later, in another request, another worker, or after a restart:
orchestrator = Chorus::Orchestrator.new(conversation_id: "6f1c2e0a")
orchestrator.handle("Now add tests for it") # sees the first exchange
```

- **`FileStore`** keeps one JSON Lines file per conversation
  (`conversations/6f1c2e0a.jsonl`). Each exchange is appended as one line,
  under a file lock, so threads and processes sharing the directory never
  split or interleave one. Ids are 1–128 letters, digits, `_` or `-`.
  `delete(id)` removes a conversation.
- **When it's read and written:** the history is loaded once, when the
  `Orchestrator` (or `Context.new(conversation_id:)`) is created, and every
  new exchange is saved as soon as the agent answers. In a server with
  several processes, build an orchestrator for each request (it's one file
  read), so each request sees what every process has saved.
- **If saving fails** (a full disk, say), `handle` raises and nothing is
  recorded, as for any other failed turn.
- **Any object with `load(id)` and `append(id, messages)` can be a store**,
  e.g. one backed by Redis. `append` must save all the messages
  it's given, or none of them. With
  [summaries](#summarizing-with-a-model) on, a store can also keep them by
  adding `load_summaries(id)` and `append_summary(id, summary)`; `FileStore`
  does, in `conversations/6f1c2e0a.summaries.jsonl`.

Files grow with each exchange and are never compacted. The slice sent to
the model stays bounded, but loading reads the whole file, so long-running
apps may want to `delete` old conversations.
[ADR 0008](docs/adr/0008-persist-conversations-through-a-store.md) explains
the design.

#### In a database

For an app on more than one machine, `ActiveRecordStore` saves
conversations in your database through ActiveRecord 7.1 or later. Your app
brings ActiveRecord: Chorus doesn't depend on it, and doesn't load this
store unless you ask for it:

```ruby
require "chorus/stores/active_record_store"

Chorus.configure do |config|
  config.store = Chorus::Stores::ActiveRecordStore.new
end
```

It needs two tables. Create them with a migration, using your app's
version in `Migration[...]`:

```ruby
class CreateChorusTables < ActiveRecord::Migration[8.1]
  def change
    create_table :chorus_exchanges do |t|
      t.string :conversation_id, limit: 255, null: false
      t.text :messages, null: false
      t.datetime :created_at, null: false
      t.index %i[conversation_id id]
    end

    create_table :chorus_summaries do |t|
      t.string :conversation_id, limit: 255, null: false
      t.text :summary, null: false
      t.datetime :created_at, null: false
      t.index %i[conversation_id id]
    end
  end
end
```

Without migrations, `Chorus::Stores::ActiveRecordStore.create_tables`
creates the same tables if they're missing.

- **One row per exchange:** each exchange is one row of `chorus_exchanges`,
  its messages stored as JSON text, so it's saved whole or not at all, and
  writers on any number of machines never interleave one. Summaries are
  rows of `chorus_summaries`. The same tables work on PostgreSQL, MySQL
  and SQLite.
- **Ids** are any String of 1–255 characters.
- **Another database:** pass the abstract class that connects to it, as in
  `ActiveRecordStore.new(base: ChatRecord)`, where `ChatRecord` calls
  `connects_to`. Pass the same `base:` to `create_tables`.
- **Connections:** each call checks a connection out of the pool and gives
  it back, unless the thread already holds one, so the threads a
  [plan](#splitting-a-request-across-agents) starts don't keep any.
- **Transactions:** if `handle` runs inside one of your transactions, the
  exchange is saved in it, and a rollback removes it from the database
  but not from the orchestrator's memory. Call `handle` outside
  transactions.
- **Old conversations:** `delete(id)` removes a conversation and its
  summaries, in one transaction. Use `created_at` to find the
  conversations nobody has written to for a while.

[ADR 0017](docs/adr/0017-save-conversations-in-a-database-through-activerecord.md)
explains the design.

### Summarizing with a model

By default, a slice tells an agent about the rest of the conversation in
two short lists of topics, which cost nothing: what the other agents were
asked, and the agent's own older requests. They keep the first words of
each question and nothing of the answers. If the research agent found that
a gem is deprecated, the coder sees only "research: Is this gem still
maintained?".

With summaries on, a small model summarizes the conversation, covering
what was asked and what each agent concluded, and every slice starts with
those summaries instead of the two lists:

```ruby
Chorus.configure do |config|
  config.summaries = :llm
end
```

The conversation is summarized in layers, so recent exchanges keep their
detail and a long conversation stays short:

```text
[Conversation so far]
Exchanges 1–50: The user built a CSV importer with the coder; research found …

Exchanges 51–60: The user asked the writer for release notes …

Exchanges 61–63: The coder added streaming to the importer …
```

- **Blocks:** the latest exchanges have a running summary, updated with
  each message. Once it covers 10 exchanges it's sealed and never
  rewritten, and a new one starts.
- **Layers:** every 5 sealed summaries are merged into one, and every 5 of
  those into one again, and so on. A slice holds at most 4 summaries per
  layer, plus the latest one.
- **Model:** Claude Haiku 5.5, at low effort, for summaries of about 200
  words each.
- **Cost:** a call is made only when a slice is built and new exchanges
  were recorded since the last update, so at most one extra call per
  message and none between the steps of a plan. On top of that comes one
  merge call every 50 exchanges (one more every 250, and so on).
- **What stays the same:** an agent's own recent exchanges still follow,
  in full. The memory and reviewer agents keep their own views.
- **Where they live:** in the `Context`, and in the
  [store](#saving-conversations) if it keeps summaries, as `FileStore`
  does. A conversation loaded from such a store picks up where it left
  off, with one call for the latest exchanges. With a store that doesn't,
  the summaries start again from the last 30 exchanges.
- **If a summary call fails,** the slice falls back to the topic lists, and
  the message is answered anyway; a failed merge is retried at the next
  message. To hear about those failures, pass your own summarizer:

  ```ruby
  summarizer = Chorus::Summarizer.new(on_fallback: ->(error) { warn "summary: #{error.message}" })
  context = Chorus::Context.new(summaries: summarizer)
  ```

[ADR 0014](docs/adr/0014-summarize-long-conversations-in-layers.md)
explains the design, which replaced the single running summary of
[ADR 0013](docs/adr/0013-keep-a-running-summary-written-by-a-model.md).

### Writing for a reader

The `:writer` agent drafts and reworks prose: emails, essays, articles, blog
posts, newsletters, poems and stories. Where the research agent is judged
on facts, the writer is judged on tone and on fit for the reader. It gives
the text ready to use, with placeholders like `[date]` for details it would
otherwise have to invent:

```ruby
orchestrator.handle("Draft a short email to my team saying the release moves to next Tuesday")
# => { agent: :writer, response: "Subject: Release moved to next Tuesday\n\nHi team, ..." }
```

- **Routing:** the keyword router sends it messages with `draft`,
  `rewrite`, `rephrase`, `proofread`, `email`, `essay`, `article`, `blog`,
  `newsletter`, `poem` or `story`. Review, coding and memory words win
  over them ("write a function that sends an email" goes to `:coder`), and
  they win over time words ("draft today's newsletter" goes to the writer,
  not web search). "write" alone isn't one of them, so "write an
  explanation of X" stays with `:research`.
- **What it sees:** the usual slice, like the coder and research agents.
  It doesn't see other agents' answers, so to rewrite one ("make that
  friendlier"), paste it into the request.

### Asking about the conversation

Most agents see only a slice: their own recent exchanges, and
one-line subjects for the rest. So none of them can answer "what did I ask
you earlier?" or "what did the coder suggest?". The `:memory` agent can.
It reads a transcript of the conversation, with who said what, and answers
from it:

```ruby
orchestrator.handle("There's a bug in my parser")
orchestrator.handle("What is the capital of France?")
orchestrator.handle("What did I ask you about earlier?")
# => { agent: :memory, response: "You asked about a bug in your parser, then ..." }
```

- **Routing:** the keyword router sends it messages with `remember`,
  `recall`, `earlier`, `previously`, `forgot` or `forget`. A coding word
  still wins ("fix the bug I mentioned earlier" goes to `:coder`), and a
  memory word wins over a time word.
- **Cost:** it reads the last 30 exchanges in full, and older ones are only
  counted. That makes its calls bigger than any other agent's. To read
  fewer, build the agent yourself with
  `Chorus::Agents::MemoryAgent.new(client: client, max_turns: 10)`, passed
  in `agents:` as in the web search example below.
- **"Remember that…"** messages go to it too: it acknowledges the note,
  which stays in the conversation from then on. With a
  [store](#saving-conversations), that includes earlier sessions.

[ADR 0009](docs/adr/0009-let-a-memory-agent-read-the-transcript.md)
explains why this one agent gets more than a slice.

### Asking for a review

The `:reviewer` agent critiques the answer you just got, whichever agent
gave it. It reads that answer in full, with the message it answered, then
your request, which can say what to look for:

```ruby
orchestrator.handle("Write a function that checks if a string is a palindrome")
orchestrator.handle("Critique that answer: does it handle punctuation?")
# => { agent: :reviewer, response: "1. It treats \"A man, a plan...\" as ..." }
```

It lists the problems it finds, most important first, and gives a
corrected version only when they call for one. Nothing is reviewed unless
you ask: a review costs one call, which sends one full answer.

- **Routing:** the keyword router sends it every message containing
  `review` or `critique`, before checking any other word, so "review my
  code" goes to `:reviewer`, not `:coder`. That also catches messages that
  don't ask for a critique ("write a review of this book");
  [`LLMRouter`](#routing-with-a-model) can tell them apart.
- **What it reviews:** the latest answer by any other agent. It skips its
  own reviews, so "critique it more harshly" still reviews the original
  answer, but it can't reach further back. If no agent has answered yet,
  it reviews what you pasted into the request ("review this function:
  …"), or says there is nothing to review.

[ADR 0010](docs/adr/0010-review-the-previous-answer-on-request.md)
explains the design.

### Splitting a request across agents

`handle` gives each message to one agent. When a request needs several,
such as research and then code, call `plan` instead. A planner splits the
request into steps, names an agent for each and the earlier steps each
one needs, runs them, then writes one answer from their results:

```ruby
result = orchestrator.plan("Explain how the Luhn checksum works, then write a Ruby method for it")
result[:response] # => "The Luhn checksum doubles every second digit ... def luhn_valid?(number) ..."
result[:steps]
# => [{ agent: :research, task: "Explain how the Luhn checksum works", after: [], response: "..." },
#     { agent: :coder, task: "Write a Ruby method that validates a number with Luhn", after: [1],
#       response: "..." }]
```

- **Each step sees** what its agent normally sees of the conversation,
  plus your request and the full results of the steps it lists in
  `after` (numbered from 1), so the coder can build on the research. It
  doesn't see the other steps' results.
- **Steps run at the same time** when they don't need each other: each
  starts in its own thread as soon as the steps it lists are done. A plan
  in which each step needs the one before it runs in order. `steps` keeps
  the plan's order, whatever order they finished in.
- **The conversation records** your request and the final answer, as one
  exchange by `:planner`. The steps aren't recorded.
- **Cost:** one call to plan, one per step, and one to write the answer
  (skipped when the plan has a single step). That's up to 7 calls, at most
  5 of them steps. A plan takes about as long as its longest chain of
  steps that need each other, but up to 5 calls can run at once, so it
  can reach your rate limits sooner. To allow fewer steps, pass your own
  planner:

  ```ruby
  client = Chorus::Client.new
  planner = Chorus::Agents::PlannerAgent.new(client: client, agents: Chorus::LLMRouter::DEFAULT_AGENTS,
                                             max_steps: 3)
  orchestrator = Chorus::Orchestrator.new(client: client, planner: planner)
  ```

- **Errors:** if the planner's answer can't be run (no steps, too many, an
  agent that doesn't exist, or an `after` that names anything but earlier
  steps), `plan` raises `Chorus::PlanningError` before any step runs. When
  a step fails, the steps already running finish, no new step starts, and
  the first error is raised. As with `handle`, nothing is recorded when a
  call fails, so you can retry, or send the message to `handle` instead.
- **Routing:** no router ever starts a plan. You decide when a request is
  worth the extra calls.

[ADR 0016](docs/adr/0016-run-independent-plan-steps-in-parallel.md)
explains the design, building on
[ADR 0011](docs/adr/0011-split-a-request-into-a-plan-on-request.md).

### Letting agents consult each other

With handoffs on, the agent answering a message can ask another agent for
help partway through its answer, then carry on with the result. For
example, the research agent explaining an algorithm can ask the coder for
a working snippet:

```ruby
orchestrator = Chorus::Orchestrator.new(handoffs: true) # or config.handoffs = true
result = orchestrator.handle("What is a Bloom filter? Show me a small Ruby version.")
result[:agent]    # => :research
result[:response] # => "A Bloom filter is ... Here's a small version: class BloomFilter ..."
result[:handoffs] # => [{ agent: :coder, task: "Write a minimal Bloom filter class in Ruby", response: "..." }]
```

- **How:** the agent is given an `ask_agent` tool naming the other agents.
  When it calls the tool, Chorus runs the named agent and returns its
  answer to the first agent as the tool's result. The first agent then
  writes the reply.
- **What the consulted agent sees:** its usual view of the conversation,
  plus your message and the task it was handed.
- **Limits:** at most 3 handoffs per message. A consulted agent can't
  consult anyone in turn.
- **The conversation records** your message and the reply, as usual. The
  handoffs appear only in `result[:handoffs]`.
- **Cost:** every call of an agent answering a message carries the tool's
  definition, and each handoff adds two calls: one for the consulted agent,
  and one for the first agent to carry on. That's why handoffs are off by
  default. With them off, nothing changes.
- **Errors:** if the consulted agent's call fails, the whole message fails
  and nothing is recorded, as with any other failed call.

Unlike [a plan](#splitting-a-request-across-agents), which splits a
request up front because you asked for one, a handoff happens when the
agent finds it needs help.
[ADR 0012](docs/adr/0012-let-an-agent-consult-another-through-a-tool.md)
explains the design.

### Searching the web

The `:web` agent answers questions that need current information (news,
releases, schedules) with Anthropic's server-side web search: the search
runs on Anthropic's servers within the API call, and the answer ends with
its sources' URLs. The keyword router sends it messages with a word about
time (`latest`, `news`, `today`, `recently`…) and no coding word.

- **Cost:** up to 5 searches per message, billed at $10 per 1,000 searches,
  plus the search results as input tokens. Only messages routed to `:web`
  pay this. To lower the cap, give the orchestrator your own agents:

  ```ruby
  client = Chorus::Client.new
  agents = {
    coder: Chorus::Agents::CoderAgent.new(client: client),
    research: Chorus::Agents::ResearchAgent.new(client: client),
    web: Chorus::Agents::WebSearchAgent.new(client: client, max_searches: 2)
  }
  orchestrator = Chorus::Orchestrator.new(client: client, agents: agents)
  ```

  The keyword router skips missing agents. Here, "Review my code" goes
  to `:coder` and "Draft an email" goes to `:research`. If nothing matches
  and you left out `:research`, the first agent in your Hash answers.

- **Requirements:** the tool needs Claude 4.6 or later. If an admin has
  turned web search off for your organization in the Claude Console, the
  agent answers without searching.
- **Long searches** that the API pauses (`pause_turn`) are resumed
  automatically, up to 5 times; only the answer's text is kept.
- **Sources as data:** `handle` and `plan` return `sources:`, the search
  results the answer cites, as `{url:, title:, agent:}` Hashes (`title`
  may be `nil`), each URL once, for citation links in a UI. They include
  the sources of an agent it consulted and of every plan step, in step
  order, each with the agent that cited it. A search result the answer
  doesn't cite isn't listed, so an answer without citations gives `[]`.
  Sources are never stored: a saved conversation keeps only the text.
  A custom agent whose `call` doesn't take `on_source:` gives none.

[ADR 0007](docs/adr/0007-search-the-web-with-the-server-side-tool.md)
explains the design, and
[ADR 0023](docs/adr/0023-return-the-sources-an-answer-cites.md) the
sources.

### Routing with a model

The default router matches keywords. It's free and instant, but it can't
tell "how does this function work?" from "how does the economy function?",
and it sends anything without a review word, a coding word, a memory word
like "earlier", a writing word like "draft" or a time word like "latest"
to `:research`. You can opt in
to `Chorus::LLMRouter`, which asks **Claude Haiku 5.5** which agent should
answer:

```ruby
Chorus.configure do |config|
  config.router = :llm
end
```

- **Cost:** one extra, small API call per message (a few hundred tokens
  at Haiku prices), made before the agent's own call.
- **Follow-ups:** the router is told which agent answered the previous turn,
  so "now add tests for it" stays with the coder.
- **Failures:** if the routing call fails, the message is routed by keyword
  among the same agents. That covers an API error after one retry, a refusal,
  or an answer that names no agent. Pass `on_fallback:` to hear about it:

  ```ruby
  router = Chorus::LLMRouter.new(on_fallback: ->(error) { warn "Routed by keyword: #{error.message}" })
  orchestrator = Chorus::Orchestrator.new(router: router)
  ```

- **Custom agents:** the router shows the model one line per agent, from
  each agent's `description`. With `config.router = :llm`, an orchestrator
  builds its router from its own agents, so give custom agents a
  description. To build the router yourself, pass
  `Chorus::LLMRouter.new(agents: { writer: "Drafts prose." })`, and, for
  another model, `client: Chorus::Client.new(model: ..., fallbacks: false)`.

Any object with `route(message)` can be a router. If its `route` also
accepts `previous_agent:`, it receives the agent that answered the last
turn. [ADR 0006](docs/adr/0006-route-with-a-small-model-as-an-opt-in.md)
explains the design.

### Streaming the answer

Pass a block to `handle` or `plan` to get the answer as it's written,
instead of waiting for the whole of it. The return value is unchanged:

```ruby
result = orchestrator.handle("Explain the Luhn checksum") do |event|
  case event
  in Chorus::Event::Text[text:] then print text
  in Chorus::Event::Handoff[agent:] then puts "\n(asking #{agent}...)"
  in Chorus::Event::Search[query:] then puts "\n(searching for #{query}...)"
  else # a type added in a later version
  end
end
result[:response] # => the whole answer, as with no block
```

- **Events:** each one is a `Data` object answering `type`:
  - `Chorus::Event::Text` (`:text`, `text`): the next fragment of the
    answer. Joined in order, the fragments are exactly `result[:response]`.
  - `Chorus::Event::Handoff` (`:handoff`, `agent`, `task`): with
    [handoffs](#letting-agents-consult-each-other) on, the agent is
    consulting another. Its own text carries on once that agent answers.
  - `Chorus::Event::Step` (`:step`, `number`, `agent`, `task`, `status`):
    in `plan`, a step has `:started` or `:finished`.
  - `Chorus::Event::Search` (`:search`, `query`, `agent`): an agent working
    on the message is searching the web for `query`. That's the agent
    answering, an agent it consulted, or any step of a plan.

  Ignore types you don't know: later versions may add some. An event's
  `to_h` and `to_json` give its fields, without its type.
- **What's streamed** is only the answer: the answering agent's text in
  `handle`, and the planner's answer in `plan` (or the step's, for a
  one-step plan). Routing, summaries, consulted agents and the steps of a
  longer plan aren't streamed, and neither is the model's thinking. Their
  web searches are, as `:search` events, which carry no answer text.
- **If the message fails partway through,** `handle` raises as usual and
  nothing is recorded: discard the text you've shown. Chorus retries a
  stream that fails only until it has sent your block a `:text` or
  `:search` event (see [When a call fails](#when-a-call-fails)), so no text
  is ever sent twice. Raising in the block, for example when your client
  has disconnected, fails the message the same way.
- **Threads:** with `plan`, step and search events come from the steps'
  threads, but the block is never called twice at once.
- **Custom agents:** an agent object whose `call` doesn't take
  `on_search:` still works, but yields no `:search` events.
- **Refusal fallbacks:** when a model declines partway through and another
  model takes over, the answer keeps what the first one wrote, and the
  second carries on from it. A search the first model started has already
  been yielded, even if it never ran.

`Chorus::Client` streams every request, with or without a block, so long
answers don't hit HTTP timeouts. The
[Sinatra example](examples/sinatra/) streams answers as server-sent events.
[ADR 0018](docs/adr/0018-stream-answers-through-a-block-of-events.md)
explains the design, and
[ADR 0020](docs/adr/0020-stream-a-search-event-from-every-agent.md) the
search events.

### Counting tokens

One message can take several API calls: the agent's own, and with the
opt-ins on, routing, summaries and consulted agents; a plan adds the
planning call and every step. The result of `handle` and `plan` counts
them all in `usage:`:

```ruby
result = orchestrator.handle("There's a bug in my sort function")
usage = result[:usage]

usage.input_tokens            # => 2_310, over every call
usage.output_tokens           # => 845
usage.cache_read_input_tokens # => 0
usage.web_search_requests     # => 0
usage.by_model                # => { "claude-opus-5-5" => { input_tokens: 2_310, ... } }
usage.calls
# => [#<data Chorus::Usage::Call purpose=:agent, agent=:coder, model="claude-opus-5-5",
#      input_tokens=2310, output_tokens=845, ..., partial=false>]
```

- **Each call** gives its `purpose` (`:agent`, `:plan`, `:router`,
  `:summary` or `:merge`), the `agent` behind it, and the `model` that
  actually answered. A call partly answered by a refusal fallback model
  gives one entry per model.
- **A response that fails partway through** (an error partway through
  the stream, a dropped connection, or an exception from your block) is
  still counted, and its call has `partial: true`, even when a retry then
  answered in full. Its input and cache
  tokens are exact, but its output tokens are the last count the stream
  gave, so the real number may be higher. Its web searches are counted
  only if the stream reached its final counts. A request that fails
  before the stream starts counts nothing: nothing was billed.
- **Tokens, not dollars:** multiply `by_model` by your own price table.
  Chorus ships none, since prices change between releases.
- **To log every call**, including those of a message that then failed
  (they were billed all the same), set a callback:

  ```ruby
  Chorus.configure do |config|
    config.on_usage = ->(call) { Rails.logger.info("claude #{call.to_h}") }
  end
  ```

- **Around several messages**, `Chorus::Usage.collect { ... }` returns the
  usage of every call made in the block, including in threads it starts.
- `usage.to_h` and `usage.to_json` give plain values, so a result can be
  written out as JSON as is. So do each call's, as in an `on_usage` that
  logs `call.to_json`.

[ADR 0015](docs/adr/0015-report-the-tokens-each-message-used.md) explains
the design, and
[ADR 0021](docs/adr/0021-report-the-usage-of-a-stream-that-fails-partway.md)
what a failed stream reports.

### When a call fails

`handle` raises instead of returning something that isn't a real answer:

- `Chorus::RefusalError`: the model declined the request (`#category` and
  `#explanation` come from the API and may be `nil`).
- `Chorus::TruncatedResponseError`: the answer was cut off at `max_tokens`
  (see `config.max_tokens`) or by the context window.
- `Chorus::APIError`: the call failed, after any retries. It exposes
  `#status` (`nil` if there was no response) and `#error_type`. Subclasses
  for the cases you may want to handle separately:
  `Chorus::AuthenticationError` (401/403), `Chorus::RateLimitError` (429),
  `Chorus::OverloadedError` (529) and `Chorus::ConnectionError`. An
  overloaded or rate-limit error that arrives partway through an answer
  raises the same classes, with a `#status` of 200, and a stream that
  stops before the answer ends raises `Chorus::ConnectionError`.

Chorus retries those failures partway through an answer too, as long as
nothing of the failed request has reached you: overloads, rate limits,
server errors (`api_error`) and dropped connections. Each request gets up
to `max_retries` retries, waiting as the SDK does (0.5 s, doubling up to
8 s). Once that request has passed text to your block or `on_text`, or a
search to `on_search`, its failure is raised instead, so no text is ever
sent twice. Each failed attempt is billed, and counted in the call's usage
with `partial: true`.

The first two share the base class `Chorus::ResponseError`, which exposes
`#stop_reason` and `#partial_text` (whatever text came back, which is not a
usable answer). A failed turn is not recorded in the context, so the same
message can simply be retried:

```ruby
begin
  result = orchestrator.handle("Summarize this design doc")
rescue Chorus::ResponseError => e
  warn "No answer (#{e.stop_reason}): #{e.message}"
end
```

### Using Chorus from several threads

`Chorus::Client`, `Chorus::Orchestrator` and `Chorus::Context` are safe to
share across threads, for example in Rails on Puma. The intended setup is
one `Orchestrator` per conversation, all sharing one `Client`:

```ruby
CLIENT = Chorus::Client.new # one per process

# then, for each new conversation:
orchestrator = Chorus::Orchestrator.new(client: CLIENT)
```

When two messages reach the **same** `Orchestrator` at once, both are
answered in parallel. Each question and its reply are always recorded
together, so concurrent messages can't mix them up. They are not ordered,
though:

- Neither message sees the other: each agent gets the conversation as it
  stood when its message arrived.
- Each exchange is recorded when its reply comes back, so `full_history`
  follows completion order, not arrival order.

If you need strict ordering, send one message at a time per conversation.
For a complete setup, see the [Sinatra example](examples/sinatra/).
To record an exchange yourself, use `Context#record_turn`. Two separate
`add_message` calls can be split by another thread.
[ADR 0005](docs/adr/0005-record-each-exchange-atomically.md) explains the
trade-offs.

## Running the tests

```bash
bundle exec rspec       # tests only
bundle exec rubocop     # lint only
bundle exec rake        # both (Rakefile default task)
```

No test makes a network call: `Chorus::Client` is always mocked, except
in the [live smoke test](#against-the-real-api). The
`ActiveRecordStore` specs run against a SQLite file in a temporary
directory, through the development-only `activerecord` and `sqlite3` gems.
CI also runs them on PostgreSQL, MySQL and ActiveRecord 7.1; see
[CONTRIBUTING](CONTRIBUTING.md) to do the same locally.

### Against the real API

`bundle exec rake live` runs a short smoke test against the real API, with
Chorus's default models and settings. It checks that the API accepts
Chorus's requests, and that its responses and stream events are what
Chorus expects:

- an answer streamed through a block, on Claude Opus 5.5;
- a web search, with its `:search` events;
- a handoff;
- a plan of two steps or more;
- the LLM router;
- a response cut short by an exception from the block, still counted as
  `partial`;
- a summary.

It prints each answer and its usage, then every call's tokens by model.

- **It's billed:** about ten short calls, mostly on Claude Opus 5.5, plus
  a web search or two, charged to the account it runs with.
- **Credentials:** the SDK's own (`ant auth login`, or
  `ANTHROPIC_API_KEY`). Without any, it says so and sends nothing.
- **Never automatic:** `rake` and CI don't run it. To run it on GitHub,
  add an `ANTHROPIC_API_KEY` repository secret, then start the "Live smoke
  test" workflow by hand from the Actions tab.
- **The model decides:** a few checks depend on what the model chooses,
  such as consulting the coder or planning two steps. If one fails, read
  its answer before suspecting Chorus.

## Running the demo

`examples/demo.rb` simulates a 9-message conversation across coding,
research, writing, web search, review and memory tasks, then sends one
request to `plan`, and one to an orchestrator with handoffs on. Last, it
replays the conversation with [summaries](#summarizing-with-a-model) on.
It makes REAL API calls (unlike the test suite).
Requires `ANTHROPIC_API_KEY`:

```bash
ANTHROPIC_API_KEY="sk-ant-..." ruby examples/demo.rb
```

For each message, the script prints the message received, the agent chosen
by the router, the size of what that agent is sent (its slice, or the
transcript or previous answer for the memory and reviewer agents), and the
response. For
the plan, it prints each step's agent, task and the steps it needed, then
the planner's answer;
for the handoff, the agents consulted, then the reply. With summaries on,
it prints the summary the coder's next slice would open with, then two
summaries of the conversation's halves merged into one, as a long
conversation's are. After each answer it prints the tokens its calls used,
and at the end the totals of every call, per model.

### In a web app

[`examples/sinatra/`](examples/sinatra/) is a small JSON chat API on
Sinatra and Puma: one shared `Client`, one `Orchestrator` per conversation,
API errors mapped to HTTP statuses, and answers streamed as server-sent
events. Its README shows how to run it, and
how the same pieces fit into a Rails app.

## Architecture

### How a message is handled

`Orchestrator#handle` asks the router which agent should answer, asks the
context for that agent's slice of the history, sends only that slice to the
agent, then records the exchange:

```mermaid
sequenceDiagram
    autonumber
    actor App as Your app
    participant O as Orchestrator
    participant R as Router
    participant C as Context
    participant A as Agent
    participant API as Anthropic API
    participant S as Store (optional)

    App->>O: handle(message)
    O->>R: route(message)
    Note over R: keywords by default,<br/>or LLMRouter asks a small model
    R-->>O: agent name, e.g. coder
    O->>C: slice_for(coder, message)
    C-->>O: the coder's slice, not the full history
    O->>A: call(slice)
    A->>API: one request, through Chorus::Client
    API-->>A: answer
    A-->>O: response
    O->>C: record_turn(message, response, coder)
    C->>S: append the exchange
    O-->>App: agent name and response
```

### What a slice contains

The context keeps the full history, but each agent gets a slice of four
parts, in this order:

```mermaid
flowchart LR
    subgraph history["Context: the full history"]
        direction TB
        others["Other agents' exchanges"]
        own["This agent's own exchanges"]
    end
    new["The new message"]

    subgraph slice["Slice sent to the agent"]
        direction TB
        s1["1. [Other agents' context]<br/>one line: which agent was asked what,<br/>the last max_summary_subjects (10) subjects"]
        s2["2. [Your earlier work]<br/>one line naming the subjects<br/>of its older exchanges"]
        s3["3. Its last max_own_turns (5)<br/>exchanges, in full"]
        s4["4. The new message"]
    end

    others -- "subjects only" --> s1
    own -- "older: subjects only" --> s2
    own -- "recent: in full" --> s3
    new --> s4
```

The other agents' answers are never sent, only what they were asked, so
a slice has a size limit, however long the conversation gets. Two agents
are exceptions: to answer questions about the conversation itself, the
memory agent reads a transcript of the last 30 exchanges (ADR 0009), and
the reviewer reads the previous answer in full (ADR 0010).

### Files

```
lib/chorus/
├── client.rb              # sole point of contact with the Anthropic API (official `anthropic` gem)
├── client/
│   ├── completion.rb       # runs one request until the turn ends (pause_turn, client tools)
│   ├── error_translation.rb # maps the SDK's exceptions onto Chorus's error classes
│   ├── stream_listener.rb  # passes streamed text and web searches to on_text / on_search
│   ├── stream_usage.rb     # the latest usage a stream reported, for a response cut short
│   └── streamed_request.rb # sends one request as a stream, returns the whole message
├── errors.rb              # Chorus's error classes (API failures, refusals, cut-off answers)
├── agent.rb                # base class: factors out the call to Client
├── agents/
│   ├── coder_agent.rb      # :coder — code, debugging, explaining code
│   ├── research_agent.rb   # :research — research, synthesis, factual Q&A
│   ├── writer_agent.rb     # :writer — emails, essays, articles, rewrites
│   ├── web_search_agent.rb # :web — current information, via server-side web search
│   ├── memory_agent.rb     # :memory — questions about the conversation itself
│   ├── reviewer_agent.rb   # :reviewer — critiques the previous answer, on request
│   └── planner_agent.rb    # Orchestrator#plan — splits a request into steps for the other agents
├── configuration.rb        # Chorus.configure: app-wide defaults
├── context.rb              # full history + slice_for (the core of the concept)
├── transcript.rb           # formats exchanges as "User: ..." / "coder: ..." lines
├── summarizer.rb           # opt-in: writes and merges summaries with a small model
├── usage.rb                # what each message's API calls used, per call and per model
├── layered_summary.rb      # opt-in: blocks of 10 exchanges, merged 5 at a time
├── stores/
│   ├── file_store.rb       # saves conversations (and their summaries) as JSON Lines files
│   ├── active_record_store.rb # opt-in: saves them in a database through ActiveRecord
│   └── message_format.rb   # how messages are written to and read from a store
├── router.rb               # default router: keyword matching, no API call
├── llm_router.rb           # opt-in router: asks a small model which agent
├── handoff.rb              # opt-in ask_agent tool: one agent consults another mid-answer
├── step_runner.rb          # runs a plan's steps, each as soon as the steps it needs are done
├── event.rb                # what handle and plan yield while streaming: Text, Handoff, Step
├── event_sink.rb           # passes one message's events to the caller's block
├── keywords.rb             # whether a custom agent or router takes a given keyword
├── sources.rb              # gathers the sources answers cite into sources:
└── orchestrator.rb         # entry point: handle(user_message), plan(user_message)
```

The reasoning behind the main design choices (why slicing instead of
replay, how messages are routed, how slices are kept bounded) is
recorded in [`docs/adr/`](docs/adr/README.md).

## CI/CD

### Continuous integration (`.github/workflows/ci.yml`)

On every push and pull request:

- **Tests** — `bundle exec rspec` across a Ruby 3.2 / 3.3 / 3.4 matrix.
- **RuboCop** — lint (`.rubocop.yml`, with `rubocop-rspec` and `rubocop-performance`).
- **bundler-audit** — scans dependencies against the RubyGems advisory database.
- **Gem build** — `gem build chorus-llm.gemspec` must succeed (catches
  gemspec errors before they break a release).

### Automated releases (`.github/workflows/release.yml`)

Versioning follows [Conventional Commits](https://www.conventionalcommits.org/)
via [release-please](https://github.com/googleapis/release-please):

1. Every commit on `main` prefixed with `feat:`, `fix:`, `feat!:`, etc. updates
   (or creates) a Release PR that bumps `lib/chorus/version.rb` and generates
   `CHANGELOG.md`.
2. Merging that PR automatically:
   - creates the Git tag (`vX.Y.Z`) and a GitHub Release,
   - publishes to [RubyGems.org](https://rubygems.org/gems/chorus-llm) via
     [Trusted Publishing](https://guides.rubygems.org/trusted-publishing/)
     (OIDC — no RubyGems API key stored as a GitHub secret).

**One-time manual configuration** (not automatable from code):

- On RubyGems.org, a trusted publisher links the `chorus-llm` gem to the
  `Amayyas/Chorus` repo, the `release.yml` workflow, and the `release`
  environment.
- In the repo's GitHub settings, a `release` environment exists
  (Settings → Environments) — used by the publish job.
- In Settings → Actions → General, *"Allow GitHub Actions to create and
  approve pull requests"* is enabled so release-please can open its Release
  PRs.

### Expected commit format

release-please needs [Conventional Commits](https://www.conventionalcommits.org/) to know what to bump:

| Prefix | Effect |
|---|---|
| `fix: ...` | patch (0.1.0 → 0.1.1) |
| `feat: ...` | minor (0.1.0 → 0.2.0) |
| `feat!: ...` or `BREAKING CHANGE:` in the body | major (0.1.0 → 1.0.0) |
| `chore:`, `docs:`, `test:`, `refactor:` | no bump, but listed in the CHANGELOG depending on config |

## Roadmap — what's NOT in the MVP (v0.1.0)

This version proves the concept with a minimal but complete foundation. It
intentionally does not include:

- **Explicit agent handoff** — an agent cannot delegate to another mid-response;
  each message is handled by a single agent from start to finish. Both now
  exist: `Orchestrator#plan` splits a request across agents up front (see
  [Splitting a request across agents](#splitting-a-request-across-agents)),
  and with handoffs on an agent can consult another partway through (see
  [Letting agents consult each other](#letting-agents-consult-each-other)).
- **LLM-generated summaries** — the other-agents summary in `slice_for` is a
  simple concatenation of truncated subjects, not an API call. That is
  still the default; layered summaries written by a model are now an
  opt-in (see [Summarizing with a model](#summarizing-with-a-model)).

See [open issues](https://github.com/Amayyas/Chorus/issues) for the full,
up-to-date backlog — the list above is the original MVP scope, not a
snapshot of everything planned.

## Contributing

Contributions are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for dev
setup, how to run checks locally, and the commit/PR conventions this project
follows. Participation is governed by the
[Code of Conduct](CODE_OF_CONDUCT.md). Found a security issue? See
[SECURITY.md](SECURITY.md) instead of opening a public issue.
