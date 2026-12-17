# frozen_string_literal: true

RSpec.describe Chorus::Handoff do
  let(:client) { instance_double(Chorus::Client) }
  let(:agents) do
    { coder: Chorus::Agents::CoderAgent.new(client: client),
      research: Chorus::Agents::ResearchAgent.new(client: client),
      custom: Class.new { def call(_slice) = "custom answer" }.new }
  end
  let(:slices) { [] }
  let(:slice_for) do
    lambda do |agent, name, task|
      slices << [agent, name, task]
      [{ role: "user", content: task }]
    end
  end

  subject(:handoff) do
    described_class.new(from: :research, agents: agents, request: "Explain Luhn, with code", slice_for: slice_for)
  end

  before { allow(client).to receive(:chat).and_return("def luhn?(n) = ...") }

  describe "#tool" do
    it "is a strict ask_agent tool whose agent is one of the other agents" do
      expect(handoff.tool).to include(
        name: "ask_agent",
        strict: true,
        input_schema: {
          type: "object",
          properties: {
            agent: { type: "string", enum: %w[coder custom] },
            task: { type: "string", description: a_string_including("makes sense on its own") }
          },
          required: %w[agent task],
          additionalProperties: false
        }
      )
    end

    it "describes the other agents, by name alone when an agent has no description" do
      expect(handoff.tool[:description])
        .to include("at most 3 times")
        .and end_with("The agents:\n- coder: #{Chorus::Agents::CoderAgent::DESCRIPTION}\n- custom")
    end
  end

  describe "#available?" do
    it "is true when there is another agent" do
      expect(handoff).to be_available
    end

    it "is false when the agent answering is the only one" do
      alone = described_class.new(from: :coder, agents: agents.slice(:coder), request: "Hi", slice_for: slice_for)

      expect(alone).not_to be_available
    end
  end

  describe "#call" do
    it "passes a Handoff event to on_event before the agent answers (ADR 0018)" do
      events = []
      allow(client).to receive(:chat) do
        events << :answered
        "def luhn?(n) = ..."
      end
      handoff = described_class.new(from: :research, agents: agents, request: "Explain Luhn", slice_for: slice_for,
                                    on_event: ->(event) { events << event })

      handoff.call("ask_agent", { agent: "coder", task: "Write luhn?" })

      expect(events).to eq([Chorus::Event::Handoff.new(agent: :coder, task: "Write luhn?"), :answered])
    end

    # ADR 0020.
    it "passes the consulted agent's searches to on_event, by that agent" do
      events = []
      allow(client).to receive(:chat) do |on_search:, **|
        on_search.call("luhn algorithm")
        "def luhn?(n) = ..."
      end
      handoff = described_class.new(from: :research, agents: agents, request: "Explain Luhn", slice_for: slice_for,
                                    on_event: ->(event) { events << event })

      handoff.call("ask_agent", { agent: "coder", task: "Write luhn?" })

      expect(events.last).to eq(Chorus::Event::Search.new(query: "luhn algorithm", agent: :coder))
    end

    # ADR 0023.
    it "adds the consulted agent's cited sources to sources, by that agent" do
      sources = []
      allow(client).to receive(:chat) do |on_source:, **|
        on_source.call("https://luhn.example", "Luhn")
        "def luhn?(n) = ..."
      end
      handoff = described_class.new(from: :research, agents: agents, request: "Explain Luhn", slice_for: slice_for,
                                    sources: sources)

      handoff.call("ask_agent", { agent: "coder", task: "Write luhn?" })

      expect(sources).to eq([{ url: "https://luhn.example", title: "Luhn", agent: :coder }])
    end

    it "keeps the sources to itself without a list to add them to" do
      allow(client).to receive(:chat) do |on_source:, **|
        on_source.call("https://luhn.example", "Luhn")
        "def luhn?(n) = ..."
      end

      expect(handoff.call("ask_agent", { agent: "coder", task: "Write luhn?" })).to eq("def luhn?(n) = ...")
    end

    it "passes no on_search to an agent whose call can't take it" do
      handoff = described_class.new(from: :research, agents: agents, request: "Explain Luhn", slice_for: slice_for,
                                    on_event: ->(_event) {})

      expect(handoff.call("ask_agent", { agent: "custom", task: "Do it" })).to eq("custom answer")
    end

    it "has the named agent answer the task, from its view of the request and the task" do
      expect(handoff.call("ask_agent", { agent: "coder", task: "Write luhn?" })).to eq("def luhn?(n) = ...")

      expect(slices).to eq([[agents[:coder], :coder,
                             "<request>\nExplain Luhn, with code\n</request>\n\n<task>\nWrite luhn?\n</task>"]])
      expect(client).to have_received(:chat).with(
        system_prompt: Chorus::Agents::CoderAgent::SYSTEM_PROMPT,
        messages: [{ role: "user",
                     content: "<request>\nExplain Luhn, with code\n</request>\n\n<task>\nWrite luhn?\n</task>" }],
        agent: :coder, on_source: instance_of(Proc)
      )
    end

    it "accepts the input with string keys" do
      expect(handoff.call("ask_agent", { "agent" => "custom", "task" => "Do it" })).to eq("custom answer")
    end

    it "keeps every handoff made" do
      handoff.call("ask_agent", { agent: "coder", task: "Write luhn?" })
      handoff.call("ask_agent", { agent: "custom", task: "Do it" })

      expect(handoff.handoffs).to eq([{ agent: :coder, task: "Write luhn?", response: "def luhn?(n) = ..." },
                                      { agent: :custom, task: "Do it", response: "custom answer" }])
    end

    it "refuses a handoff past #{described_class::MAX_HANDOFFS}, without running the agent" do
      described_class::MAX_HANDOFFS.times { handoff.call("ask_agent", { agent: "custom", task: "Do it" }) }

      expect { handoff.call("ask_agent", { agent: "coder", task: "Write luhn?" }) }
        .to raise_error(Chorus::ToolError, described_class::LIMIT_MESSAGE)
      expect(client).not_to have_received(:chat)
    end

    {
      "another tool" => ["web_search", { agent: "coder", task: "x" }, "Unknown tool: web_search"],
      "an unknown agent" => ["ask_agent", { agent: "astrologer", task: "x" }, 'Unknown agent: "astrologer"'],
      "the agent answering" => ["ask_agent", { agent: "research", task: "x" }, 'Unknown agent: "research"'],
      "no agent" => ["ask_agent", { task: "x" }, "Unknown agent: nil"],
      "no task" => ["ask_agent", { agent: "coder" }, "The task is empty"],
      "a blank task" => ["ask_agent", { agent: "coder", task: " " }, "The task is empty"],
      "a task that isn't a string" => ["ask_agent", { agent: "coder", task: 1 }, "The task is empty"]
    }.each do |problem, (name, input, message)|
      it "sends back an error for #{problem}, and doesn't count it" do
        expect { handoff.call(name, input) }.to raise_error(Chorus::ToolError, message)
        expect(handoff.handoffs).to be_empty
      end
    end

    it "lets the consulted agent's errors through" do
      allow(client).to receive(:chat).and_raise(Chorus::RefusalError.new(partial_text: ""))

      expect { handoff.call("ask_agent", { agent: "coder", task: "Write luhn?" }) }
        .to raise_error(Chorus::RefusalError)
    end
  end
end
