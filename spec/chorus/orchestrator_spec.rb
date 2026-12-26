# frozen_string_literal: true

require "tmpdir"

RSpec.describe Chorus::Orchestrator do
  let(:client) { instance_double(Chorus::Client) }

  subject(:orchestrator) { described_class.new(client: client) }

  before do
    allow(client).to receive(:chat).and_return("mocked response")
  end

  it "never touches the network — the client is a test double throughout" do
    orchestrator.handle("There's a bug in my code")
    orchestrator.handle("What is the capital of France?")

    expect(client).to have_received(:chat).twice
  end

  it "routes a coding task to the coder agent and returns its response" do
    result = orchestrator.handle("There's a bug in my code")

    expect(result).to match(agent: :coder, response: "mocked response", sources: [], usage: an_instance_of(Chorus::Usage))
  end

  it "routes a question about current events to the web search agent" do
    result = orchestrator.handle("What's the latest news on the Mars mission?")

    expect(result).to match(agent: :web, response: "mocked response", sources: [], usage: an_instance_of(Chorus::Usage))
    expect(client).to have_received(:chat).with(hash_including(tools: [hash_including(name: "web_search")]))
  end

  it "routes a question about the conversation to the memory agent, with a transcript" do
    orchestrator.handle("There's a bug in my code")
    result = orchestrator.handle("What did I ask you earlier?")

    expect(result[:agent]).to eq(:memory)
    transcript = a_string_including("User: There's a bug in my code\n\ncoder: mocked response")
    expect(client).to have_received(:chat).with(
      system_prompt: Chorus::Agents::MemoryAgent::SYSTEM_PROMPT, messages: [{ role: "user", content: transcript }],
      agent: :memory, on_source: instance_of(Proc)
    )
  end

  it "routes a request for a review to the reviewer, with the previous answer in full" do
    orchestrator.handle("There's a bug in my code")
    result = orchestrator.handle("Review that answer")

    expect(result[:agent]).to eq(:reviewer)
    review = "<task>\nThere's a bug in my code\n</task>\n\n<answer agent=\"coder\">\nmocked response\n</answer>" \
             "\n\n<request>\nReview that answer\n</request>"
    expect(client).to have_received(:chat).with(
      system_prompt: Chorus::Agents::ReviewerAgent::SYSTEM_PROMPT, messages: [{ role: "user", content: review }],
      agent: :reviewer, on_source: instance_of(Proc)
    )
  end

  it "gives a custom agent object without slice_from the usual slice, ending with the message" do
    custom = Class.new { def call(slice) = "Saw #{slice.size} message(s), the last: #{slice.last[:content]}" }.new
    router = instance_double(Chorus::Router, route: :custom)
    orchestrator = described_class.new(client: client, router: router, agents: { custom: custom })

    expect(orchestrator.handle("Hello")[:response]).to eq("Saw 1 message(s), the last: Hello")
    expect(orchestrator.handle("Hello again")[:response]).to eq("Saw 3 message(s), the last: Hello again")
  end

  it "routes a request for prose to the writer agent, which uses the orchestrator's client" do
    result = orchestrator.handle("Draft an email to the team about the release")

    expect(result).to match(agent: :writer, response: "mocked response", sources: [], usage: an_instance_of(Chorus::Usage))
    expect(client).to have_received(:chat).with(hash_including(system_prompt: Chorus::Agents::WriterAgent::SYSTEM_PROMPT))
  end

  it "keeps the conversation in the context it was given" do
    context = Chorus::Context.new
    orchestrator = described_class.new(client: client, context: context)

    orchestrator.handle("There's a bug in my code")

    expect(orchestrator.context).to be(context)
    expect(context.full_history.map(&:content)).to eq(["There's a bug in my code", "mocked response"])
  end

  it "routes a research task to the research agent and returns its response" do
    result = orchestrator.handle("What is the capital of France?")

    expect(result).to match(agent: :research, response: "mocked response", sources: [], usage: an_instance_of(Chorus::Usage))
  end

  it "records both the user message and the agent's response in the context" do
    orchestrator.handle("There's a bug in my code")

    history = orchestrator.context.full_history
    expect(history.size).to eq(2)
    expect(history[0]).to have_attributes(role: :user, content: "There's a bug in my code", agent: nil)
    expect(history[1]).to have_attributes(role: :assistant, content: "mocked response", agent: :coder)
  end

  it "passes the built context slice (not the raw full history) to the agent" do
    orchestrator.handle("What is the capital of France?")

    expect(client).to have_received(:chat).with(
      system_prompt: instance_of(String),
      messages: [{ role: "user", content: "What is the capital of France?" }],
      agent: :research, on_source: instance_of(Proc)
    )
  end

  it "records the exchange in a single step, so other threads can't split the pair" do
    allow(orchestrator.context).to receive(:record_turn).and_call_original
    allow(orchestrator.context).to receive(:add_message).and_call_original

    orchestrator.handle("There's a bug in my code")

    expect(orchestrator.context).to have_received(:record_turn)
      .with(user_message: "There's a bug in my code", response: "mocked response", agent: :coder).once
    expect(orchestrator.context).not_to have_received(:add_message)
  end

  # ADR 0005: concurrent calls are answered in parallel, don't see each
  # other, and each one's turn is recorded whole once its reply is back.
  context "when several threads call #handle at once" do
    let(:messages) { Array.new(6) { |i| "Fix bug number #{i}" } }
    let(:arrived) { Queue.new }
    let(:release) { Queue.new }
    let(:slices) { Queue.new }

    before do
      # Every call waits inside the "API" until all of them have arrived, so
      # all the slices are built before any turn is recorded.
      allow(client).to receive(:chat) do |messages:, **|
        slices << messages
        arrived << true
        release.pop
        "reply to #{messages.last[:content]}"
      end
    end

    def handle_concurrently
      threads = messages.map { |message| Thread.new { orchestrator.handle(message) } }
      messages.size.times { arrived.pop }
      messages.size.times { release << true }
      threads.map(&:value)
    end

    it "calls the API in parallel and returns each caller its own reply" do
      results = handle_concurrently

      expect(results.map { |result| result[:response] }).to eq(messages.map { |message| "reply to #{message}" })
    end

    it "records every turn whole, each question directly followed by its own reply" do
      handle_concurrently

      history = orchestrator.context.full_history
      pairs = history.each_slice(2).map { |question, reply| [question.content, reply.content] }
      expect(pairs).to match_array(messages.map { |message| [message, "reply to #{message}"] })
    end

    it "builds each slice without the turns still in flight" do
      handle_concurrently

      expect(Array.new(slices.size) { slices.pop }).to all(satisfy { |slice| slice.size == 1 })
    end
  end

  context "when the agent's call fails" do
    let(:refusal) { Chorus::RefusalError.new(partial_text: "") }

    it "lets the error reach the caller" do
      allow(client).to receive(:chat).and_raise(refusal)

      expect { orchestrator.handle("There's a bug in my code") }.to raise_error(refusal)
    end

    it "leaves the context exactly as it was" do
      orchestrator.handle("There's a bug in my code")
      allow(client).to receive(:chat).and_raise(refusal)

      expect { orchestrator.handle("Now fix this other bug") }.to raise_error(Chorus::RefusalError)
      expect(orchestrator.context.full_history.map(&:content))
        .to eq(["There's a bug in my code", "mocked response"])
    end

    it "lets the same message be retried cleanly" do
      allow(client).to receive(:chat).and_raise(refusal)
      expect { orchestrator.handle("There's a bug in my code") }.to raise_error(Chorus::RefusalError)

      allow(client).to receive(:chat).and_return("fixed")
      orchestrator.handle("There's a bug in my code")

      expect(orchestrator.context.full_history.map(&:content)).to eq(["There's a bug in my code", "fixed"])
    end
  end

  describe "with handoffs on" do
    subject(:orchestrator) { described_class.new(client: client, handoffs: true) }

    let(:task) { "Write a Ruby method luhn?(number)" }

    # The answering agent (given a tool_handler) consults the coder, then
    # answers; the consulted coder (given none) returns a snippet.
    before do
      allow(client).to receive(:chat) do |tool_handler: nil, **|
        next "def luhn?(number) = ..." unless tool_handler

        "Luhn doubles every second digit. #{tool_handler.call('ask_agent', { agent: 'coder', task: task })}"
      end
    end

    it "lets the agent consult another, and returns the reply with the handoffs" do
      expect(orchestrator.handle("What is the Luhn checksum?")).to match(
        agent: :research,
        response: "Luhn doubles every second digit. def luhn?(number) = ...",
        handoffs: [{ agent: :coder, task: task, response: "def luhn?(number) = ..." }],
        sources: [], usage: an_instance_of(Chorus::Usage)
      )
    end

    it "gives the answering agent the ask_agent tool, over the other agents" do
      orchestrator.handle("What is the Luhn checksum?")

      expect(client).to have_received(:chat).with(
        hash_including(system_prompt: Chorus::Agents::ResearchAgent::SYSTEM_PROMPT,
                       messages: [{ role: "user", content: "What is the Luhn checksum?" }],
                       tools: [hash_including(name: "ask_agent",
                                              input_schema: hash_including(properties: hash_including(
                                                agent: { type: "string", enum: %w[coder web memory reviewer writer] }
                                              )))],
                       tool_handler: an_instance_of(Chorus::Handoff))
      )
    end

    it "gives the consulted agent its usual view of the request and the task, and no tool" do
      orchestrator.context.record_turn(user_message: "There's a bug in my code", response: "Fixed", agent: :coder)
      orchestrator.handle("What is the Luhn checksum?")

      expect(client).to have_received(:chat).with(
        system_prompt: Chorus::Agents::CoderAgent::SYSTEM_PROMPT,
        messages: [{ role: "user", content: "There's a bug in my code" },
                   { role: "assistant", content: "Fixed" },
                   { role: "user",
                     content: "<request>\nWhat is the Luhn checksum?\n</request>\n\n<task>\n#{task}\n</task>" }],
        agent: :coder, on_source: instance_of(Proc)
      )
    end

    it "keeps the web agent's own tool next to ask_agent" do
      orchestrator.handle("What's the latest news on the Mars mission?")

      expect(client).to have_received(:chat)
        .with(hash_including(tools: [hash_including(name: "web_search"), hash_including(name: "ask_agent")]))
    end

    it "records only the message and the reply" do
      orchestrator.handle("What is the Luhn checksum?")

      expect(orchestrator.context.full_history.map { |message| [message.role, message.agent, message.content] })
        .to eq([[:user, nil, "What is the Luhn checksum?"],
                [:assistant, :research, "Luhn doubles every second digit. def luhn?(number) = ..."]])
    end

    it "returns no handoffs when the agent didn't consult anyone" do
      allow(client).to receive(:chat).and_return("Paris")

      expect(orchestrator.handle("What is the capital of France?"))
        .to match(agent: :research, response: "Paris", handoffs: [], sources: [], usage: an_instance_of(Chorus::Usage))
    end

    it "offers no tool to a custom agent whose call takes only the slice" do
      custom = Class.new { def call(slice) = "Saw #{slice.size} message(s)" }.new
      router = instance_double(Chorus::Router, route: :custom)
      agents = { custom: custom, coder: Chorus::Agents::CoderAgent.new(client: client) }
      orchestrator = described_class.new(client: client, router: router, agents: agents, handoffs: true)

      expect(orchestrator.handle("Hello"))
        .to match(agent: :custom, response: "Saw 1 message(s)", handoffs: [], sources: [], usage: an_instance_of(Chorus::Usage))
    end

    it "offers no tool when there is no other agent" do
      allow(client).to receive(:chat).and_return("Fixed")
      agents = { coder: Chorus::Agents::CoderAgent.new(client: client) }
      orchestrator = described_class.new(client: client, agents: agents, handoffs: true,
                                         router: instance_double(Chorus::Router, route: :coder))

      orchestrator.handle("Fix it")

      expect(client).to have_received(:chat).with(system_prompt: Chorus::Agents::CoderAgent::SYSTEM_PROMPT,
                                                  messages: [{ role: "user", content: "Fix it" }], agent: :coder,
                                                  on_source: instance_of(Proc))
    end

    it "records nothing when the consulted agent fails" do
      allow(client).to receive(:chat) do |tool_handler: nil, **|
        raise Chorus::RefusalError.new(partial_text: "") unless tool_handler

        tool_handler.call("ask_agent", { agent: "coder", task: task })
      end

      expect { orchestrator.handle("What is the Luhn checksum?") }.to raise_error(Chorus::RefusalError)
      expect(orchestrator.context.full_history).to be_empty
    end

    it "is on for a default orchestrator when Chorus.configure turns it on" do
      Chorus.configure { |config| config.handoffs = true }

      expect(described_class.new(client: client).handle("What is the Luhn checksum?")).to have_key(:handoffs)
    end

    it "is off by default: no tool, and the usual return value" do
      allow(client).to receive(:chat).and_return("Paris")

      expect(described_class.new(client: client).handle("What is the capital of France?"))
        .to match(agent: :research, response: "Paris", sources: [], usage: an_instance_of(Chorus::Usage))
      expect(client).to have_received(:chat).with(system_prompt: Chorus::Agents::ResearchAgent::SYSTEM_PROMPT,
                                                  messages: [{ role: "user",
                                                               content: "What is the capital of France?" }],
                                                  agent: :research, on_source: instance_of(Proc))
    end
  end

  describe "#plan" do
    let(:request) { "Explain the Luhn checksum, then implement it in Ruby" }
    let(:steps) do
      [{ agent: "research", task: "Explain Luhn", after: [] }, { agent: "coder", task: "Implement Luhn", after: [1] }]
    end

    # The planning call answers with `steps`, the answer call with "final
    # answer", and every step with its task's result.
    before do
      allow(client).to receive(:chat) do |system_prompt:, messages:, **options|
        if options[:output_schema] then { steps: steps }.to_json
        elsif system_prompt == Chorus::Agents::PlannerAgent::ANSWER_PROMPT then "final answer"
        else "result of #{messages.last[:content][%r{<task>\n(.*)\n</task>\z}, 1]}"
        end
      end
    end

    # [system_prompt, messages] of every call made to an agent for a step
    def step_calls
      calls = []
      expect(client).to have_received(:chat).at_least(:once) do |system_prompt:, messages:, **options|
        planner_call = options[:output_schema] || system_prompt == Chorus::Agents::PlannerAgent::ANSWER_PROMPT
        calls << [system_prompt, messages] unless planner_call
      end
      calls
    end

    it "runs each step with the agent the planner named, then answers from their results" do
      expect(orchestrator.plan(request)).to match(
        agent: :planner,
        response: "final answer",
        steps: [{ agent: :research, task: "Explain Luhn", after: [], response: "result of Explain Luhn" },
                { agent: :coder, task: "Implement Luhn", after: [1], response: "result of Implement Luhn" }],
        sources: [], usage: an_instance_of(Chorus::Usage)
      )
    end

    it "runs steps that don't need each other at the same time" do
      steps.replace([{ agent: "research", task: "Explain Luhn", after: [] },
                     { agent: "coder", task: "Implement Luhn", after: [] }])
      coder_done = Queue.new
      allow(client).to receive(:chat).with(hash_including(system_prompt: Chorus::Agents::CoderAgent::SYSTEM_PROMPT)) do
        coder_done << true
        "code"
      end
      allow(client).to receive(:chat)
        .with(hash_including(system_prompt: Chorus::Agents::ResearchAgent::SYSTEM_PROMPT)) do
        coder_done.pop(timeout: 5) ? "explained while the coder worked" : "explained alone"
      end

      expect(orchestrator.plan(request)[:steps].map { |step| step[:response] })
        .to eq(["explained while the coder worked", "code"])
    end

    it "gives a step only the results of the steps it lists" do
      steps.replace([{ agent: "research", task: "Explain Luhn", after: [] },
                     { agent: "research", task: "List card brands", after: [] },
                     { agent: "coder", task: "Implement Luhn", after: [1] }])
      orchestrator.plan(request)

      _prompt, coder_slice = step_calls.find { |prompt, _| prompt == Chorus::Agents::CoderAgent::SYSTEM_PROMPT }
      expect(coder_slice.last[:content]).to include("result of Explain Luhn")
      expect(coder_slice.last[:content]).not_to include("List card brands")
    end

    it "plans from the planner's slice, over this orchestrator's agents and their descriptions" do
      orchestrator.plan(request)

      expect(orchestrator.planner.agents).to eq(Chorus::LLMRouter::DEFAULT_AGENTS)
      expect(client).to have_received(:chat)
        .with(hash_including(system_prompt: orchestrator.planner.system_prompt,
                             messages: [{ role: "user", content: request }]))
    end

    it "shows the planner its own earlier plans in full" do
      orchestrator.plan(request)
      orchestrator.plan("Now add tests for it")

      expect(client).to have_received(:chat).with(hash_including(
                                                    output_schema: anything,
                                                    messages: [{ role: "user", content: request },
                                                               { role: "assistant", content: "final answer" },
                                                               { role: "user", content: "Now add tests for it" }]
                                                  ))
    end

    it "gives the answer call the original request" do
      orchestrator.plan(request)

      expect(client).to have_received(:chat).with(
        system_prompt: Chorus::Agents::PlannerAgent::ANSWER_PROMPT,
        messages: [{ role: "user", content: a_string_starting_with("<request>\n#{request}\n</request>") }],
        agent: :planner
      )
    end

    it "gives a custom agent object without slice_from its own usual slice" do
      custom = Class.new do
        attr_reader :slices

        def description = "Does custom things."

        def call(slice)
          (@slices ||= []) << slice
          "custom result"
        end
      end.new
      router = instance_double(Chorus::Router, route: :custom)
      orchestrator = described_class.new(client: client, router: router, agents: { custom: custom })
      steps.replace([{ agent: "custom", task: "Do it", after: [] }])

      orchestrator.handle("Earlier custom request")
      orchestrator.plan(request)

      expect(custom.slices.last.first(2)).to eq([{ role: "user", content: "Earlier custom request" },
                                                 { role: "assistant", content: "custom result" }])
    end

    it "gives each step its agent's usual slice, with the request and the earlier results" do
      orchestrator.handle("There's a bug in my code")
      orchestrator.plan(request)

      (research_prompt, research_slice), (coder_prompt, coder_slice) = step_calls.last(2)
      expect(research_prompt).to eq(Chorus::Agents::ResearchAgent::SYSTEM_PROMPT)
      expect(research_slice.last[:content])
        .to eq("<request>\n#{request}\n</request>\n\n<task>\nExplain Luhn\n</task>")
      expect(coder_prompt).to eq(Chorus::Agents::CoderAgent::SYSTEM_PROMPT)
      expect(coder_slice.first[:content]).to eq("There's a bug in my code")
      expect(coder_slice.last[:content])
        .to include("<earlier_steps>", "result of Explain Luhn", "<task>\nImplement Luhn")
    end

    it "lets a step's agent build its own view, as the memory agent does" do
      steps.replace([{ agent: "memory", task: "List what I asked", after: [] }])
      orchestrator.plan(request)

      _prompt, slice = step_calls.last
      expect(slice.last[:content]).to start_with("<transcript>").and include("<task>\nList what I asked\n</task>")
    end

    it "uses a one-step plan's result as the answer, without another call" do
      steps.replace([{ agent: "coder", task: "Implement Luhn", after: [] }])

      expect(orchestrator.plan(request)[:response]).to eq("result of Implement Luhn")
      expect(client).to have_received(:chat).twice
    end

    it "records the request and the answer as one exchange by the planner" do
      orchestrator.plan(request)

      expect(orchestrator.context.full_history.map { |message| [message.role, message.agent, message.content] })
        .to eq([[:user, nil, request], [:assistant, :planner, "final answer"]])
    end

    it "uses the planner it was given" do
      planner = Chorus::Agents::PlannerAgent.new(client: client, agents: { coder: "Writes code." }, max_steps: 1)
      steps.replace([{ agent: "coder", task: "Implement Luhn", after: [] }])

      expect(described_class.new(client: client, planner: planner).plan(request)[:steps].size).to eq(1)
      expect(client).to have_received(:chat).with(hash_including(system_prompt: planner.system_prompt))
    end

    it "builds the default planner once" do
      planner = orchestrator.planner

      expect(orchestrator.planner).to be(planner)
    end

    it "runs no step and records nothing when the plan can't be run" do
      steps.replace([])

      expect { orchestrator.plan(request) }.to raise_error(Chorus::PlanningError)
      expect(client).to have_received(:chat).once
      expect(orchestrator.context.full_history).to be_empty
    end

    it "records nothing when a step fails" do
      allow(client).to receive(:chat).with(hash_including(system_prompt: Chorus::Agents::CoderAgent::SYSTEM_PROMPT))
                                     .and_raise(Chorus::RefusalError.new(partial_text: ""))

      expect { orchestrator.plan(request) }.to raise_error(Chorus::RefusalError)
      expect(orchestrator.context.full_history).to be_empty
    end
  end

  # ADR 0018. `stream` writes an answer in parts, passing each to on_text
  # when it's given one, as the real client does.
  shared_context "with a block for events" do
    let(:events) { [] }

    def text(value) = Chorus::Event::Text.new(text: value)

    def search(query, agent) = Chorus::Event::Search.new(query: query, agent: agent)

    def stream(*parts, on_text:)
      parts.each { |part| on_text&.call(part) }
      parts.join
    end
  end

  describe "#handle with a block" do
    include_context "with a block for events"

    let(:bug) { "There's a bug in my code" }

    def history = orchestrator.context.full_history.map(&:content)

    before do
      allow(client).to receive(:chat) { |on_text: nil, **| stream("Check the ", "loop bound.", on_text: on_text) }
    end

    it "yields the answer's text as it's written, then returns and records the whole of it" do
      result = orchestrator.handle(bug) { |event| events << event }

      expect(events).to eq([text("Check the "), text("loop bound.")])
      expect(events.map(&:type)).to eq(%i[text text])
      expect(result).to match(agent: :coder, response: "Check the loop bound.", sources: [], usage: an_instance_of(Chorus::Usage))
      expect(history).to eq([bug, "Check the loop bound."])
    end

    it "asks the client for no stream, and no searches, without a block" do
      orchestrator.handle(bug)

      expect(client).to have_received(:chat).with(hash_excluding(:on_text, :on_search))
    end

    # ADR 0020.
    it "yields a Search event as the agent searches the web, amid its text" do
      allow(client).to receive(:chat) do |on_text:, on_search:, **|
        on_search.call("ruby 3.5")
        stream("Ruby 3.5 ", "is out.", on_text: on_text)
      end

      result = orchestrator.handle("What's the latest news on Ruby?") { |event| events << event }

      expect(events).to eq([search("ruby 3.5", :web), text("Ruby 3.5 "), text("is out.")])
      expect(result[:response]).to eq("Ruby 3.5 is out.")
    end

    it "records nothing when the answer fails after its first text" do
      allow(client).to receive(:chat) do |on_text:, **|
        on_text.call("Check the ")
        raise Chorus::OverloadedError, "Overloaded"
      end

      expect { orchestrator.handle(bug) { |event| events << event } }.to raise_error(Chorus::OverloadedError)
      expect(events).to eq([text("Check the ")])
      expect(history).to be_empty
    end

    it "fails the message, recording nothing, when the block raises" do
      disconnected = Class.new(StandardError)

      expect { orchestrator.handle(bug) { raise disconnected } }.to raise_error(disconnected)
      expect(history).to be_empty
    end

    it "yields a custom agent's whole answer as one event when its call takes no on_text" do
      custom = Class.new { def call(_slice) = "All at once" }.new
      orchestrator = described_class.new(client: client, router: instance_double(Chorus::Router, route: :custom),
                                         agents: { custom: custom })

      expect(orchestrator.handle("Hello") { |event| events << event }[:response]).to eq("All at once")
      expect(events).to eq([text("All at once")])
    end

    it "yields a Handoff event as the agent consults another, whose own text isn't streamed" do
      task = "Write a Ruby method luhn?(number)"
      allow(client).to receive(:chat) do |on_text: nil, tool_handler: nil, **|
        next stream("def luhn?(number) = ...", on_text: on_text) unless tool_handler

        stream("Let me ask. ", on_text: on_text) + tool_handler.call("ask_agent", { agent: "coder", task: task }) +
          stream(" Done.", on_text: on_text)
      end
      orchestrator = described_class.new(client: client, handoffs: true)

      result = orchestrator.handle("What is the Luhn checksum?") { |event| events << event }

      expect(events).to eq([text("Let me ask. "), Chorus::Event::Handoff.new(agent: :coder, task: task),
                            text(" Done.")])
      expect(events[1].type).to eq(:handoff)
      expect(result[:response]).to eq("Let me ask. def luhn?(number) = ... Done.")
    end

    it "yields the searches of the agent answering and of the one it consults, by each agent" do
      allow(client).to receive(:chat) do |on_text: nil, on_search: nil, tool_handler: nil, **|
        if tool_handler
          on_search.call("luhn checksum")
          tool_handler.call("ask_agent", { agent: "web", task: "Look up Luhn" }) + stream(" Done.", on_text:)
        else
          on_search.call("luhn")
          "Luhn is a checksum."
        end
      end
      orchestrator = described_class.new(client: client, handoffs: true)

      orchestrator.handle("What is the Luhn checksum?") { |event| events << event }

      handoff = Chorus::Event::Handoff.new(agent: :web, task: "Look up Luhn")
      expect(events).to eq([search("luhn checksum", :research), handoff, search("luhn", :web), text(" Done.")])
    end
  end

  describe "#plan with a block" do
    include_context "with a block for events"

    let(:steps) { [{ agent: "research", task: "A", after: [] }, { agent: "coder", task: "B", after: [1] }] }

    def step(number, agent, task, status) = Chorus::Event::Step.new(number:, agent:, task:, status:)

    before do
      allow(client).to receive(:chat) do |system_prompt:, on_text: nil, output_schema: nil, **|
        if output_schema then { steps: steps }.to_json
        elsif system_prompt == Chorus::Agents::PlannerAgent::ANSWER_PROMPT then stream("All ", "done.", on_text:)
        else stream("step result", on_text: on_text)
        end
      end
    end

    it "yields each step as it starts and finishes, then streams only the planner's answer" do
      result = orchestrator.plan("Explain it, then code it") { |event| events << event }

      expect(events).to eq([step(1, :research, "A", :started), step(1, :research, "A", :finished),
                            step(2, :coder, "B", :started), step(2, :coder, "B", :finished),
                            text("All "), text("done.")])
      expect(events.first.type).to eq(:step)
      expect(result[:response]).to eq("All done.")
    end

    it "yields every step's searches, by its agent, though only the answer's text is streamed" do
      allow(client).to receive(:chat) do |system_prompt:, agent:, on_search: nil, output_schema: nil, **options|
        if output_schema then { steps: steps }.to_json
        elsif system_prompt == Chorus::Agents::PlannerAgent::ANSWER_PROMPT
          stream("All ", "done.", on_text: options[:on_text])
        else
          on_search.call("about #{agent}")
          "step result"
        end
      end

      orchestrator.plan("Explain it, then code it") { |event| events << event }

      expect(events).to eq([step(1, :research, "A", :started), search("about research", :research),
                            step(1, :research, "A", :finished), step(2, :coder, "B", :started),
                            search("about coder", :coder), step(2, :coder, "B", :finished),
                            text("All "), text("done.")])
    end

    it "streams the step's answer for a one-step plan" do
      steps.replace([{ agent: "coder", task: "B", after: [] }])

      result = orchestrator.plan("Code it") { |event| events << event }

      expect(events).to eq([step(1, :coder, "B", :started), text("step result"), step(1, :coder, "B", :finished)])
      expect(result[:response]).to eq("step result")
    end

    it "never runs the block twice at once, though steps run in parallel" do
      steps.replace(Array.new(4) { |index| { agent: "research", task: "T#{index}", after: [] } })
      running = 0
      most = 0

      orchestrator.plan("Research four things") do
        running += 1
        most = [most, running].max
        sleep 0.01
        running -= 1
      end

      expect(most).to eq(1)
    end
  end

  # ADR 0023.
  describe "sources" do
    it "returns those the answering agent and the one it consulted cited, by each agent, each URL once" do
      allow(client).to receive(:chat) do |on_source:, tool_handler: nil, **|
        if tool_handler
          reply = tool_handler.call("ask_agent", { agent: "web", task: "Look up Luhn" })
          on_source.call("https://luhn.example", "Luhn")
          on_source.call("https://wiki.example", "Wiki")
          reply
        else
          on_source.call("https://luhn.example", "Luhn, found first")
          "Luhn is a checksum."
        end
      end
      orchestrator = described_class.new(client: client, handoffs: true)

      expect(orchestrator.handle("What is the Luhn checksum?")[:sources])
        .to eq([{ url: "https://luhn.example", title: "Luhn, found first", agent: :web },
                { url: "https://wiki.example", title: "Wiki", agent: :research }])
    end

    it "returns a plan's in step order, whichever step finished first" do
      steps = [{ agent: "research", task: "A", after: [] }, { agent: "coder", task: "B", after: [] }]
      allow(client).to receive(:chat) do |agent:, output_schema: nil, on_source: nil, **|
        next { steps: steps }.to_json if output_schema
        next "All done." if agent == :planner

        sleep 0.05 if agent == :research
        on_source.call("https://#{agent}.example", agent.to_s)
        on_source.call("https://shared.example", "by #{agent}")
        "step result"
      end

      expect(orchestrator.plan("Explain it, and code it")[:sources])
        .to eq([{ url: "https://research.example", title: "research", agent: :research },
                { url: "https://shared.example", title: "by research", agent: :research },
                { url: "https://coder.example", title: "coder", agent: :coder }])
    end
  end

  # ADR 0015. The client double records one call per chat, as the real
  # client does, named after its purpose and agent.
  describe "usage" do
    before do
      allow(client).to receive(:chat) do |purpose: :agent, agent: nil, output_schema: nil, **|
        zero = Chorus::Usage::FIELDS.to_h { |field| [field, 0] }
        Chorus::Usage.record(Chorus::Usage::Call.new(purpose: purpose, agent: agent, model: "m", **zero,
                                                     input_tokens: 10))
        next "ok" unless output_schema

        { steps: [{ agent: "research", task: "A", after: [] }, { agent: "coder", task: "B", after: [1] }] }.to_json
      end
    end

    def purposes(result) = result[:usage].calls.map { |call| [call.purpose, call.agent] }

    # The routing call's answer names no agent, so the message is routed by
    # keyword: the call still counts.
    it "counts every call #handle made for the message, routing included" do
      router = Chorus::LLMRouter.new(client: client)
      result = described_class.new(client: client, router: router).handle("There's a bug in my code")

      expect(purposes(result)).to eq([[:router, nil], %i[agent coder]])
      expect(result[:usage].input_tokens).to eq(20)
    end

    it "counts each message on its own" do
      orchestrator.handle("Fix my parser")

      expect(purposes(orchestrator.handle("Is the gem maintained?"))).to eq([%i[agent research]])
    end

    it "counts the planning call, every step and the answer in #plan" do
      expect(purposes(orchestrator.plan("Explain it, then code it")))
        .to eq([%i[plan planner], %i[agent research], %i[agent coder], %i[agent planner]])
    end
  end

  describe "with a saved conversation" do
    let(:tmpdir) { Dir.mktmpdir("chorus-orchestrator") }
    let(:store) { Chorus::Stores::FileStore.new(File.join(tmpdir, "conversations")) }

    after { FileUtils.rm_rf(tmpdir) }

    before { Chorus.configure { |config| config.store = store } }

    it "continues the conversation in a new orchestrator, as after a restart" do
      described_class.new(client: client, conversation_id: "abc").handle("There's a bug in my code")

      later = described_class.new(client: client, conversation_id: "abc")
      later.handle("Now add tests for the code")

      expect(later.context.full_history.map(&:content)).to eq(
        ["There's a bug in my code", "mocked response", "Now add tests for the code", "mocked response"]
      )
      expect(client).to have_received(:chat).with(
        system_prompt: anything,
        messages: [
          { role: "user", content: "There's a bug in my code" },
          { role: "assistant", content: "mocked response" },
          { role: "user", content: "Now add tests for the code" }
        ],
        agent: :coder, on_source: instance_of(Proc)
      )
    end

    it "rejects both a context and a conversation id" do
      expect { described_class.new(client: client, context: Chorus::Context.new, conversation_id: "abc") }
        .to raise_error(ArgumentError, "pass either context: or conversation_id:, not both")
    end
  end

  it "builds its default client and context from Chorus.configure" do
    Chorus.configure do |config|
      config.api_key = "configured-key"
      config.model = "claude-sonnet-5-5"
      config.max_own_turns = 2
    end
    allow(Chorus::Client).to receive(:new).and_call_original

    orchestrator = described_class.new

    expect(Chorus::Client).to have_received(:new).with(no_args)
    expect(orchestrator.context.max_own_turns).to eq(2)
  end

  describe "routing" do
    # Records what `route` received; answers :coder.
    let(:router_class) do
      Class.new do
        attr_reader :calls

        def initialize = @calls = []
      end
    end

    def router_with(&route)
      router_class.new.tap { |router| router.define_singleton_method(:route, &route) }
    end

    it "tells the router which agent answered the previous turn" do
      router = router_with do |message, previous_agent: nil|
        calls << [message, previous_agent]
        :coder
      end
      orchestrator = described_class.new(client: client, router: router)

      orchestrator.handle("Fix this bug")
      orchestrator.handle("Now add tests for it")

      expect(router.calls).to eq([["Fix this bug", nil], ["Now add tests for it", :coder]])
    end

    it "passes the previous agent to a router whose route takes any keywords" do
      router = router_with do |message, **options|
        calls << [message, options]
        :coder
      end
      orchestrator = described_class.new(client: client, router: router)

      orchestrator.handle("Fix this bug")
      orchestrator.handle("And this one")

      expect(router.calls.last).to eq(["And this one", { previous_agent: :coder }])
    end

    it "still works with a custom router whose route takes only the message" do
      router = router_with do |message|
        calls << message
        :coder
      end
      orchestrator = described_class.new(client: client, router: router)

      orchestrator.handle("Fix this bug")

      expect(router.calls).to eq(["Fix this bug"])
    end

    it "routes writing, memory and review requests with just the README's web search agents" do
      agents = {
        coder: Chorus::Agents::CoderAgent.new(client: client),
        research: Chorus::Agents::ResearchAgent.new(client: client),
        web: Chorus::Agents::WebSearchAgent.new(client: client, max_searches: 2)
      }
      assistant = described_class.new(client: client, agents: agents)

      expect(assistant.handle("Draft a short email")[:agent]).to eq(:research)
      expect(assistant.handle("What did I ask earlier?")[:agent]).to eq(:research)
      expect(assistant.handle("Review my code")[:agent]).to eq(:coder)
    end

    it "uses the keyword router by default" do
      expect(orchestrator.instance_variable_get(:@router)).to be_a(Chorus::Router)
    end

    context "with config.router = :llm" do
      before { Chorus.configure { |config| config.router = :llm } }

      it "routes with an LLMRouter that knows this orchestrator's agents" do
        Chorus.configure { |config| config.api_key = "test-key" }
        writer = instance_double(Chorus::Agent, description: "Drafts prose.")

        router = described_class.new(client: client, agents: { writer: writer }).instance_variable_get(:@router)

        expect(router).to be_a(Chorus::LLMRouter)
        expect(router.agents).to eq(writer: "Drafts prose.")
      end

      it "rejects custom agents with no description" do
        silent = instance_double(Chorus::Agent, description: nil)

        expect { described_class.new(client: client, agents: { silent: silent }) }
          .to raise_error(ArgumentError, "No description for agent(s): silent")
      end
    end

    it "rejects an unknown config.router" do
      Chorus.configure { |config| config.router = :magic }

      expect { described_class.new(client: client) }
        .to raise_error(ArgumentError, "Chorus.configuration.router must be :keyword or :llm, got :magic")
    end
  end

  it "raises for a message routed to an agent that isn't registered" do
    router = instance_double(Chorus::Router)
    allow(router).to receive(:route).and_return(:unknown_agent)
    orchestrator = described_class.new(client: client, router: router)

    expect { orchestrator.handle("anything") }.to raise_error(ArgumentError, /unknown_agent/i)
  end
end
