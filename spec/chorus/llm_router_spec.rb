# frozen_string_literal: true

RSpec.describe Chorus::LLMRouter do
  subject(:router) { described_class.new(client: client) }

  let(:client) { instance_double(Chorus::Client) }

  def answer(json)
    allow(client).to receive(:chat).and_return(json)
  end

  def sent_request
    request = nil
    expect(client).to have_received(:chat) { |**kwargs| request = kwargs }
    request
  end

  describe "#route" do
    it "returns the agent the model chose" do
      answer('{"agent": "coder"}')

      expect(router.route("Why does my loop never end?")).to eq(:coder)
    end

    it "constrains the answer to the agent names with a JSON schema" do
      answer('{"agent": "research"}')
      router.route("What is the capital of France?")

      expect(sent_request[:output_schema]).to eq(
        type: "object",
        properties: { agent: { type: "string", enum: %w[coder research web memory reviewer writer] } },
        required: ["agent"],
        additionalProperties: false
      )
    end

    it "describes each agent to the model" do
      answer('{"agent": "research"}')
      router.route("What is the capital of France?")

      expect(sent_request[:system_prompt])
        .to include("- coder: #{Chorus::Agents::CoderAgent::DESCRIPTION}")
        .and include("- research: #{Chorus::Agents::ResearchAgent::DESCRIPTION}")
    end

    it "sends the message alone when there is no previous agent" do
      answer('{"agent": "research"}')
      router.route("What is the capital of France?")

      expect(sent_request[:messages]).to eq(
        [{ role: "user", content: "<message>\nWhat is the capital of France?\n</message>" }]
      )
    end

    it "tells the model which agent answered the previous turn" do
      answer('{"agent": "coder"}')
      router.route("Now add tests for it", previous_agent: :coder)

      expect(sent_request[:messages].first[:content])
        .to eq("<previous_agent>coder</previous_agent>\n<message>\nNow add tests for it\n</message>")
    end

    it "keeps the routing call small" do
      answer('{"agent": "coder"}')
      router.route("Fix this")

      expect(sent_request[:max_tokens]).to eq(described_class::MAX_TOKENS)
    end

    it "reports its call's usage as routing" do
      answer('{"agent": "coder"}')
      router.route("Fix this")

      expect(sent_request[:purpose]).to eq(:router)
    end
  end

  describe "#route when the routing call fails" do
    let(:failures) { [] }
    let(:router) do
      described_class.new(client: client, on_fallback: ->(error) { failures << error })
    end

    {
      "an API error" => Chorus::OverloadedError.new("overloaded", status: 529),
      "a refusal" => Chorus::RefusalError.new(partial_text: ""),
      "a cut-off answer" => Chorus::TruncatedResponseError.new(stop_reason: "max_tokens", partial_text: "{")
    }.each do |what, error|
      it "routes by keyword instead after #{what}, and reports it" do
        allow(client).to receive(:chat).and_raise(error)

        expect(router.route("There's a bug in my code")).to eq(:coder)
        expect(failures).to eq([error])
      end
    end

    {
      "isn't JSON" => "coder",
      "names an unknown agent" => '{"agent": "astrologer"}',
      "isn't an object" => '["coder"]',
      "has no agent field" => '{"name": "coder"}'
    }.each do |what, text|
      it "routes by keyword instead when the answer #{what}" do
        answer(text)

        expect(router.route("What is the capital of France?")).to eq(:research)
        expect(failures).to contain_exactly(an_instance_of(Chorus::RoutingError))
        expect(failures.first.message).to include(text.inspect)
      end
    end

    it "works without an on_fallback callback" do
      allow(client).to receive(:chat).and_raise(Chorus::ConnectionError.new("timed out"))

      expect(described_class.new(client: client).route("Fix this bug")).to eq(:coder)
    end

    it "falls back within its own agents when the routing call fails" do
      allow(client).to receive(:chat).and_raise(Chorus::ConnectionError.new("timed out"))
      limited = described_class.new(client: client, agents: { "guide" => "Answers questions.", web: "Searches." })

      expect(limited.route("Draft an email")).to eq(:guide)
      expect(limited.route("Review today's news")).to eq(:web)
    end

    it "passes the previous agent on to the fallback router" do
      fallback = instance_double(Chorus::Router, route: :research)
      allow(client).to receive(:chat).and_raise(Chorus::ConnectionError.new("timed out"))

      described_class.new(client: client, fallback: fallback).route("Hi", previous_agent: :coder)

      expect(fallback).to have_received(:route).with("Hi", previous_agent: :coder)
    end

    it "lets other errors through" do
      allow(client).to receive(:chat).and_raise(NoMethodError)

      expect { router.route("Fix this bug") }.to raise_error(NoMethodError)
    end
  end

  describe ".new" do
    it "chooses between the built-in agents by default" do
      expect(router.agents).to eq(coder: Chorus::Agents::CoderAgent::DESCRIPTION,
                                  research: Chorus::Agents::ResearchAgent::DESCRIPTION,
                                  web: Chorus::Agents::WebSearchAgent::DESCRIPTION,
                                  memory: Chorus::Agents::MemoryAgent::DESCRIPTION,
                                  reviewer: Chorus::Agents::ReviewerAgent::DESCRIPTION,
                                  writer: Chorus::Agents::WriterAgent::DESCRIPTION)
    end

    it "accepts custom agents, with names as strings or symbols" do
      router = described_class.new(client: client, agents: { "writer" => "Drafts prose.", reviewer: "Critiques." })

      expect(router.agents).to eq(writer: "Drafts prose.", reviewer: "Critiques.")
    end

    it "rejects an empty list of agents" do
      expect { described_class.new(client: client, agents: {}) }
        .to raise_error(ArgumentError, "LLMRouter needs at least one agent")
    end

    it "rejects an agent without a description" do
      expect { described_class.new(client: client, agents: { coder: "Code.", writer: nil, reviewer: " " }) }
        .to raise_error(ArgumentError, "No description for agent(s): writer, reviewer")
    end

    it "builds its own client for Claude Haiku 5.5, low effort, no refusal fallbacks, 1 retry, 30 s timeout" do
      Chorus.configure { |config| config.api_key = "test-key" }
      allow(Chorus::Client).to receive(:new).and_call_original

      described_class.new

      expect(Chorus::Client).to have_received(:new).with(
        model: "claude-haiku-5-5", effort: "low", fallbacks: false, max_retries: 1, timeout: 30
      )
    end
  end

  # The real Client and SDK against stubbed HTTP: checks the request that
  # actually goes over the wire.
  describe "the HTTP request" do
    include StreamHelpers

    let(:api_url) { "https://api.anthropic.com/v1/messages" }
    let(:expected_output_config) do
      {
        "effort" => "low",
        "format" => {
          "type" => "json_schema",
          "schema" => {
            "type" => "object",
            "properties" => {
              "agent" => { "type" => "string", "enum" => %w[coder research web memory reviewer writer] }
            },
            "required" => ["agent"], "additionalProperties" => false
          }
        }
      }
    end

    before do
      Chorus.configure { |config| config.api_key = "test-key" }
      stub_request(:post, api_url).to_return(
        stream_response(
          { id: "msg_1", type: "message", role: "assistant", model: "claude-haiku-5-5",
            content: [{ type: "text", text: '{"agent":"coder"}' }],
            stop_reason: "end_turn", stop_sequence: nil, usage: { input_tokens: 120, output_tokens: 8 } }
        )
      )
    end

    it "asks Haiku 5.5 for JSON matching the schema, without the fallbacks beta" do
      expect(described_class.new.route("Why does my loop never end?")).to eq(:coder)

      expect(
        a_request(:post, api_url).with do |request|
          body = JSON.parse(request.body)
          body["model"] == "claude-haiku-5-5" && !body.key?("fallbacks") &&
            !request.headers.key?("Anthropic-Beta") && body["output_config"] == expected_output_config
        end
      ).to have_been_made.once
    end
  end
end
