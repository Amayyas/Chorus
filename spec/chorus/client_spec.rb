# frozen_string_literal: true

RSpec.describe Chorus::Client do
  subject(:client) { described_class.new(api_key: "test-key") }

  # Every Net::HTTP::Post that `chat` sends, for asserting on headers/body.
  let(:sent_requests) { [] }
  let(:http) { instance_double(Net::HTTP, :use_ssl= => true, :read_timeout= => nil) }

  # Stubs the HTTP round-trip so `chat` sees `body` as the API's JSON
  # response, and records the outgoing request in `sent_requests`.
  def stub_response(body)
    response = api_response(body)
    allow(http).to receive(:request) do |request|
      sent_requests << request
      response
    end
    allow(Net::HTTP).to receive(:new).and_return(http)
  end

  def api_response(body)
    Net::HTTPOK.new("1.1", "200", "OK").tap do |response|
      allow(response).to receive(:body).and_return(JSON.generate(body))
    end
  end

  def sent_body
    JSON.parse(sent_requests.last.body)
  end

  def stub_response_content(blocks, stop_reason: "end_turn")
    stub_response(content: blocks, stop_reason: stop_reason)
  end

  def chat
    client.chat(system_prompt: "You are helpful.", messages: [{ role: "user", content: "Hi" }])
  end

  describe "#chat" do
    it "returns the text of a single text block" do
      stub_response_content([{ type: "text", text: "Hello!" }])

      expect(chat).to eq("Hello!")
    end

    # The shape the API returns with citations enabled: the answer is split at
    # each cited span, and the spacing lives inside the blocks.
    it "joins every text block in order, with no separator" do
      stub_response_content(
        [
          { type: "text", text: "According to the document, " },
          { type: "text", text: "the grass is green", citations: [{ type: "char_location" }] },
          { type: "text", text: " and " },
          { type: "text", text: "the sky is blue", citations: [{ type: "char_location" }] },
          { type: "text", text: "." }
        ]
      )

      expect(chat).to eq("According to the document, the grass is green and the sky is blue.")
    end

    it "skips non-text blocks such as thinking and tool results" do
      stub_response_content(
        [
          { type: "thinking", thinking: "", signature: "sig" },
          { type: "text", text: "Let me check. " },
          { type: "server_tool_use", id: "srvtoolu_1", name: "web_search", input: {} },
          { type: "web_search_tool_result", tool_use_id: "srvtoolu_1", content: [] },
          { type: "text", text: "Found it." }
        ]
      )

      expect(chat).to eq("Let me check. Found it.")
    end

    it "returns an empty string when the response has no text block" do
      stub_response_content([{ type: "thinking", thinking: "", signature: "sig" }])

      expect(chat).to eq("")
    end

    it "returns an empty string when the response has no content at all" do
      stub_response(id: "msg_1", type: "message")

      expect(chat).to eq("")
    end

    it "treats a stop_sequence stop as a complete answer" do
      stub_response_content([{ type: "text", text: "Done" }], stop_reason: "stop_sequence")

      expect(chat).to eq("Done")
    end
  end

  describe "the request #chat sends" do
    before { stub_response_content([{ type: "text", text: "ok" }]) }

    it "waits up to 10 minutes for the response" do
      chat

      expect(http).to have_received(:read_timeout=).with(600)
    end

    it "uses Anthropic API version 2026-10-21" do
      chat

      expect(sent_requests.last["anthropic-version"]).to eq("2026-10-21")
    end

    it "defaults to Claude Opus 5.5, medium effort and room for thinking plus the reply" do
      chat

      expect(sent_body).to include(
        "model" => "claude-opus-5-5", "max_tokens" => 16_000, "output_config" => { "effort" => "medium" }
      )
    end

    it "sends the system prompt and messages as given" do
      chat

      expect(sent_body).to include(
        "system" => "You are helpful.", "messages" => [{ "role" => "user", "content" => "Hi" }]
      )
    end

    it "uses the model and effort passed to Client.new" do
      client = described_class.new(api_key: "test-key", model: "claude-sonnet-5-5", effort: "high")
      client.chat(system_prompt: "s", messages: [])

      expect(sent_body).to include("model" => "claude-sonnet-5-5", "output_config" => { "effort" => "high" })
    end

    it "leaves effort out of the request when it is nil" do
      described_class.new(api_key: "test-key", effort: nil).chat(system_prompt: "s", messages: [])

      expect(sent_body).not_to have_key("output_config")
    end
  end

  describe "refusal fallbacks in the request" do
    before { stub_response_content([{ type: "text", text: "ok" }]) }

    it "opts into server-side fallbacks by default" do
      chat

      expect(sent_requests.last["anthropic-beta"]).to eq("server-side-fallback-2026-07-01")
      expect(sent_body).to include("fallbacks" => "default")
    end

    it "sends neither the beta header nor the parameter when fallbacks: false" do
      described_class.new(api_key: "test-key", fallbacks: false).chat(system_prompt: "s", messages: [])

      expect(sent_requests.last["anthropic-beta"]).to be_nil
      expect(sent_body).not_to have_key("fallbacks")
    end
  end

  describe "#chat when a fallback model answered" do
    # Non-streaming: a declined partial is left out, and a `fallback` block
    # marks where the other model took over.
    it "returns the fallback model's answer" do
      stub_response_content(
        [
          { type: "fallback", from: { model: "claude-opus-5-5" }, to: { model: "claude-opus-4-8" } },
          { type: "text", text: "Here is the port scanner." }
        ]
      )

      expect(chat).to eq("Here is the port scanner.")
    end
  end

  describe ".new" do
    it "rejects an unknown effort level" do
      expect { described_class.new(api_key: "test-key", effort: "extreme") }.to raise_error(
        ArgumentError, "effort must be one of low, medium, high, xhigh, max or nil, got \"extreme\""
      )
    end

    it "requires an API key" do
      expect { described_class.new(api_key: "") }.to raise_error(Chorus::MissingAPIKeyError)
    end
  end

  describe "#chat with a thinking model" do
    it "returns only the answer when a thinking block comes first" do
      stub_response_content([{ type: "thinking", thinking: "", signature: "sig" }, { type: "text", text: "42" }])

      expect(chat).to eq("42")
    end
  end

  describe "#chat when the model declines (stop_reason: refusal)" do
    it "raises RefusalError with the category and explanation from stop_details" do
      stub_response(
        content: [],
        stop_reason: "refusal",
        stop_details: { type: "refusal", category: "cyber", explanation: "Declined by a safety classifier." }
      )

      expect { chat }.to raise_error(Chorus::RefusalError, "The model declined the request (cyber)") { |error|
        expect(error).to have_attributes(
          stop_reason: "refusal", category: "cyber",
          explanation: "Declined by a safety classifier.", partial_text: ""
        )
      }
    end

    it "keeps text written before a mid-answer refusal as partial_text, not as the answer" do
      stub_response(content: [{ type: "text", text: "Sure, first you" }], stop_reason: "refusal", stop_details: nil)

      expect { chat }.to raise_error(Chorus::RefusalError) { |error|
        expect(error).to have_attributes(partial_text: "Sure, first you", category: nil, explanation: nil)
      }
    end

    it "omits the category from the message when stop_details is null" do
      stub_response(content: [], stop_reason: "refusal", stop_details: nil)

      expect { chat }.to raise_error(Chorus::RefusalError, "The model declined the request")
    end

    it "can be rescued as a ResponseError" do
      stub_response(content: [], stop_reason: "refusal", stop_details: nil)

      expect { chat }.to raise_error(Chorus::ResponseError)
    end
  end

  describe "#chat when the answer is cut off" do
    %w[max_tokens model_context_window_exceeded].each do |stop_reason|
      it "raises TruncatedResponseError with the partial text on #{stop_reason}" do
        stub_response_content([{ type: "text", text: "The three steps are: one, two" }], stop_reason: stop_reason)

        expect { chat }.to raise_error(
          Chorus::TruncatedResponseError, "The response was cut off before it finished (#{stop_reason})"
        ) { |error|
          expect(error).to have_attributes(stop_reason: stop_reason, partial_text: "The three steps are: one, two")
        }
      end
    end

    it "can be rescued as a ResponseError" do
      stub_response_content([], stop_reason: "max_tokens")

      expect { chat }.to raise_error(Chorus::ResponseError)
    end
  end
end
