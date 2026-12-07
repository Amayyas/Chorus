# frozen_string_literal: true

RSpec.describe Chorus::Client do
  subject(:client) { described_class.new(api_key: "test-key") }

  # Stubs the HTTP round-trip so `chat` sees `body` as the API's JSON
  # response. Only the response side is faked here; asserting on the request
  # shape is the job of the HTTP-contract specs tracked in #9.
  def stub_response(body)
    response = Net::HTTPOK.new("1.1", "200", "OK")
    allow(response).to receive(:body).and_return(JSON.generate(body))

    http = instance_double(Net::HTTP, :use_ssl= => true, request: response)
    allow(Net::HTTP).to receive(:new).and_return(http)
  end

  def stub_response_content(blocks)
    stub_response(content: blocks)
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
  end
end
