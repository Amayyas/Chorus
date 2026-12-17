# frozen_string_literal: true

# These specs exercise the real Anthropic SDK and fake only the HTTP layer
# (WebMock), so they check the JSON the SDK actually sends and parses — the
# HTTP contract from #9 — and the SDK's retry behaviour as Chorus sees it.
RSpec.describe Chorus::Client do
  include StreamHelpers

  subject(:client) { described_class.new(api_key: "test-key") }

  let(:api_url) { "https://api.anthropic.com/v1/messages" }

  # The SDK waits between retries by calling `sleep` on its own client, and
  # Chorus between retries of a stream that failed once open with
  # `Kernel.sleep` (ADR 0022); stub both so retry specs run instantly.
  before do
    allow(client.instance_variable_get(:@anthropic)).to receive(:sleep)
    allow(Kernel).to receive(:sleep)
  end

  # A complete Messages API response body.
  def message_body(content:, stop_reason: "end_turn", stop_details: nil, usage: { input_tokens: 10, output_tokens: 5 },
                   model: "claude-opus-5-5")
    {
      id: "msg_1", type: "message", role: "assistant", model: model,
      content: content, stop_reason: stop_reason, stop_sequence: nil, stop_details: stop_details,
      usage: usage
    }
  end

  def json_response(status, body, headers = {})
    { status: status, body: JSON.generate(body), headers: { "content-type" => "application/json" }.merge(headers) }
  end

  def error_response(status, type)
    json_response(status, { type: "error", error: { type: type, message: "#{type} happened" } })
  end

  # Stubs the endpoint with `responses`, returned in order (the last repeats).
  def stub_api(*responses)
    stub_request(:post, api_url).to_return(*responses)
  end

  def stub_content(blocks, **)
    stub_api(stream_response(message_body(content: blocks, **)))
  end

  def chat(on: client)
    on.chat(system_prompt: "You are helpful.", messages: [{ role: "user", content: "Hi" }])
  end

  def sent_body
    body = nil
    expect(a_request(:post, api_url).with { |request| body = JSON.parse(request.body) }).to have_been_made.at_least_once
    body
  end

  describe "#chat" do
    it "returns the text of a single text block" do
      stub_content([{ type: "text", text: "Hello!" }])

      expect(chat).to eq("Hello!")
    end

    # The shape the API returns with citations enabled: the answer is split at
    # each cited span, and the spacing lives inside the blocks (#8).
    it "joins every text block in order, with no separator" do
      stub_content(
        [
          { type: "text", text: "According to the document, " },
          { type: "text", text: "the grass is green", citations: [] },
          { type: "text", text: " and " },
          { type: "text", text: "the sky is blue", citations: [] },
          { type: "text", text: "." }
        ]
      )

      expect(chat).to eq("According to the document, the grass is green and the sky is blue.")
    end

    it "skips thinking, tool and fallback blocks" do
      stub_content(
        [
          { type: "fallback", from: { model: "claude-opus-5-5" }, to: { model: "claude-opus-4-8" } },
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
      stub_content([{ type: "thinking", thinking: "", signature: "sig" }])

      expect(chat).to eq("")
    end

    it "treats a stop_sequence stop as a complete answer" do
      stub_content([{ type: "text", text: "Done" }], stop_reason: "stop_sequence")

      expect(chat).to eq("Done")
    end
  end

  describe "#chat (the request it sends)" do
    before { stub_content([{ type: "text", text: "ok" }]) }

    it "uses Anthropic API version 2026-10-21 and opts into refusal fallbacks" do
      chat

      expect(
        a_request(:post, api_url).with(
          headers: { "anthropic-version" => "2026-10-21", "anthropic-beta" => "server-side-fallback-2026-07-01" }
        )
      ).to have_been_made.once
    end

    it "defaults to Claude Opus 5.5, medium effort, room for thinking, fallbacks, and a stream" do
      chat

      expect(sent_body).to eq(
        "model" => "claude-opus-5-5", "max_tokens" => 64_000, "system" => "You are helpful.",
        "messages" => [{ "role" => "user", "content" => "Hi" }],
        "output_config" => { "effort" => "medium" }, "fallbacks" => "default", "stream" => true
      )
    end

    it "uses the model, effort and max_tokens passed to Client.new" do
      chat(on: described_class.new(api_key: "test-key", model: "claude-sonnet-5-5", effort: "high",
                                   max_tokens: 16_000))

      expect(sent_body).to include("model" => "claude-sonnet-5-5", "output_config" => { "effort" => "high" },
                                   "max_tokens" => 16_000)
    end

    it "lets a max_tokens passed to #chat win over the client's" do
      described_class.new(api_key: "test-key", max_tokens: 16_000)
                     .chat(system_prompt: "Route.", messages: [{ role: "user", content: "Hi" }], max_tokens: 1024)

      expect(sent_body["max_tokens"]).to eq(1024)
    end

    it "leaves effort out of the request when it is nil" do
      chat(on: described_class.new(api_key: "test-key", effort: nil))

      expect(sent_body).not_to have_key("output_config")
    end

    context "with an output_schema" do
      let(:schema) { { type: "object", properties: { agent: { type: "string" } }, required: ["agent"] } }

      def chat_with_schema(on: client)
        on.chat(system_prompt: "Route.", messages: [{ role: "user", content: "Hi" }], output_schema: schema)
      end

      it "asks for JSON output matching it, alongside the effort" do
        chat_with_schema

        expect(sent_body["output_config"]).to eq(
          "effort" => "medium",
          "format" => {
            "type" => "json_schema",
            "schema" => { "type" => "object", "properties" => { "agent" => { "type" => "string" } },
                          "required" => ["agent"] }
          }
        )
      end

      it "sends the format alone when effort is nil" do
        chat_with_schema(on: described_class.new(api_key: "test-key", effort: nil))

        expect(sent_body["output_config"].keys).to eq(["format"])
      end
    end

    it "sends neither the beta header nor the parameter when fallbacks: false" do
      chat(on: described_class.new(api_key: "test-key", fallbacks: false))

      expect(sent_body).not_to have_key("fallbacks")
      expect(a_request(:post, api_url).with { |request| request.headers.key?("Anthropic-Beta") }).not_to have_been_made
    end
  end

  # ADR 0018.
  describe "#chat streaming the answer" do
    let(:fragments) { [] }

    def chat_streaming
      client.chat(system_prompt: "You are helpful.", messages: [{ role: "user", content: "Hi" }],
                  on_text: ->(text) { fragments << text })
    end

    it "passes each fragment of text to on_text as it arrives, never the thinking" do
      stub_content([{ type: "thinking", thinking: "Hmm.", signature: "sig" }, { type: "text", text: "Hello there!" }])

      expect(chat_streaming).to eq("Hello there!")
      expect(fragments).to eq(["Hello ", "there!"])
    end

    it "keeps the declined model's text after a fallback partway through, as it was streamed" do
      stub_content(
        [{ type: "text", text: "Sure, the first" },
         { type: "fallback", from: { model: "claude-opus-5-5" }, to: { model: "claude-opus-4-8" } },
         { type: "text", text: " step is to plan." }]
      )

      expect(chat_streaming).to eq("Sure, the first step is to plan.")
      expect(fragments.join).to eq("Sure, the first step is to plan.")
    end

    it "raises an error that arrives partway through, without retrying, after the text before it" do
      stub_api(stream_response(message_body(content: [{ type: "text", text: "Half an ans" }]),
                               error: { type: "overloaded_error", message: "Overloaded" }))

      expect { chat_streaming }.to raise_error(Chorus::OverloadedError, /Overloaded/) { |error|
        expect(error).to have_attributes(status: 200, error_type: "overloaded_error")
      }
      expect(fragments).to eq(["Half ", "an ans"])
      expect(a_request(:post, api_url)).to have_been_made.once
    end

    it "raises a rate limit partway through as a RateLimitError, and any other error as an APIError" do
      stub_api(stream_response(message_body(content: []), error: { type: "rate_limit_error", message: "Slow down" }),
               stream_response(message_body(content: []), error: { type: "api_error", message: "Internal" }))
      no_retries = described_class.new(api_key: "test-key", max_retries: 0)

      expect { chat(on: no_retries) }.to raise_error(Chorus::RateLimitError)
      expect { chat(on: no_retries) }.to raise_error(Chorus::APIError, /Internal/) { |error|
        expect(error.class).to eq(Chorus::APIError)
      }
    end

    it "raises ConnectionError when the stream ends before the message does" do
      cut = stream_response(message_body(content: [{ type: "text", text: "Half an ans" }]))
      stub_api(cut.merge(body: cut[:body].sub(/event: message_delta.*/m, "")), cut.merge(body: ""))

      ended = /ended before the message was complete/
      2.times do
        expect { chat_streaming }.to raise_error(Chorus::ConnectionError, ended) { |error|
          expect(error.status).to eq(200)
        }
      end
    end

    it "lets an exception from on_text through unchanged, closing the stream, and doesn't retry" do
      stub_content([{ type: "text", text: "Hello there!" }])
      disconnected = Class.new(StandardError)
      streams = []
      messages = client.instance_variable_get(:@anthropic).beta.messages
      allow(messages).to receive(:stream).and_wrap_original do |original, **params|
        stream = original.call(**params)
        allow(stream).to receive(:close).and_call_original
        streams << stream
        stream
      end

      expect do
        client.chat(system_prompt: "You are helpful.", messages: [{ role: "user", content: "Hi" }],
                    on_text: ->(_text) { raise disconnected })
      end.to raise_error(disconnected)
      expect(streams.first).to have_received(:close)
      expect(a_request(:post, api_url)).to have_been_made.once
    end

    it "streams the same request without on_text" do
      stub_content([{ type: "text", text: "Hello there!" }])

      expect(chat).to eq("Hello there!")
      expect(sent_body).to include("stream" => true)
    end
  end

  # ADR 0020.
  describe "#chat passing on web searches" do
    let(:heard) { [] }

    def search(query, id: "srvtoolu_1", name: "web_search")
      { type: "server_tool_use", id: id, name: name, input: { query: query } }
    end

    def searched(content, stop_reason: "end_turn")
      stream_response(message_body(content: content, stop_reason: stop_reason))
    end

    def chat_listening(on_text: ->(text) { heard << [:text, text] })
      client.chat(system_prompt: "Search.", messages: [{ role: "user", content: "Ruby news?" }],
                  on_text: on_text, on_search: ->(query) { heard << [:search, query] })
    end

    it "passes each web search's query to on_search, in order with the text, across a resume" do
      stub_api(searched([{ type: "text", text: "Let me look" }, search("ruby 3.5")], stop_reason: "pause_turn"),
               searched([search("ruby 3.5 release date", id: "srvtoolu_2"), { type: "text", text: "It's out." }]))

      expect(chat_listening).to eq("Let me lookIt's out.")
      expect(heard).to eq([[:text, "Let m"], [:text, "e look"], [:search, "ruby 3.5"],
                           [:search, "ruby 3.5 release date"], [:text, "It's"], [:text, " out."]])
    end

    it "passes on searches without on_text" do
      stub_content([search("ruby 3.5"), { type: "text", text: "It's out." }])

      expect(chat_listening(on_text: nil)).to eq("It's out.")
      expect(heard).to eq([[:search, "ruby 3.5"]])
    end

    it "passes on nothing for another server tool, a client tool call, or a search with no query" do
      stub_content([search("https://ruby-lang.org", name: "web_fetch"),
                    { type: "server_tool_use", id: "srvtoolu_2", name: "web_search", input: {} },
                    { type: "tool_use", id: "toolu_1", name: "web_search", input: { query: "ruby" } }],
                   stop_reason: "tool_use")

      chat_listening(on_text: nil)

      expect(heard).to be_empty
    end

    it "skips a search whose input isn't valid JSON" do
      response = stream_response(message_body(content: [search("ruby"), { type: "text", text: "Done." }]))
      stub_api(response.merge(body: response[:body].sub('{\"query\":\"ruby\"}', '{\"query\":')))

      expect(chat_listening(on_text: nil)).to eq("Done.")
      expect(heard).to be_empty
    end

    it "streams the same request with only on_search" do
      stub_content([{ type: "text", text: "It's out." }])

      chat_listening(on_text: nil)

      expect(sent_body).to include("stream" => true)
    end
  end

  # ADR 0022.
  describe "#chat retrying a stream that fails partway through" do
    let(:answer) { stream_response(message_body(content: [{ type: "text", text: "Recovered" }])) }
    let(:heard) { [] }

    def failing(type, content: [])
      stream_response(message_body(content: content), error: { type: type, message: "#{type} happened" })
    end

    def chat_listening(on: client, on_text: ->(text) { heard << text }, on_search: nil)
      on.chat(system_prompt: "You are helpful.", messages: [{ role: "user", content: "Hi" }],
              on_text: on_text, on_search: on_search)
    end

    def no_retries = described_class.new(api_key: "test-key", max_retries: 0)

    %w[overloaded_error rate_limit_error api_error].each do |type|
      it "retries a stream failed by an #{type} event, waiting as the SDK does" do
        stub_api(failing(type), answer)
        allow(Kernel).to receive(:rand).and_return(0.5)

        expect(chat).to eq("Recovered")
        expect(a_request(:post, api_url)).to have_been_made.twice
        expect(Kernel).to have_received(:sleep).once.with(0.4375)
      end
    end

    it "retries a stream that ends before the message does" do
      stub_api(answer.merge(body: answer[:body].sub(/event: message_delta.*/m, "")), answer)

      expect(chat).to eq("Recovered")
      expect(a_request(:post, api_url)).to have_been_made.twice
    end

    it "retries a connection that fails while the stream is read" do
      stub_api(answer)
      opened = 0
      messages = client.instance_variable_get(:@anthropic).beta.messages
      allow(messages).to receive(:stream).and_wrap_original do |original, **params|
        stream = original.call(**params)
        opened += 1
        allow(stream).to receive(:each).and_raise(Anthropic::Errors::APIConnectionError.new(url: nil)) if opened == 1
        stream
      end

      expect(chat).to eq("Recovered")
      expect(opened).to eq(2)
    end

    it "retries with callbacks when the failed stream passed nothing to them, such as thinking" do
      stub_api(failing("overloaded_error", content: [{ type: "thinking", thinking: "Hmm.", signature: "sig" },
                                                     { type: "text", text: "Not heard" }]), answer)

      expect(chat_listening(on_text: nil, on_search: ->(query) { heard << query })).to eq("Recovered")
      expect(heard).to be_empty
    end

    it "retries the request that failed, though an earlier one of the call passed text on, which it keeps" do
      paused = stream_response(message_body(content: [{ type: "text", text: "Searching. " }],
                                            stop_reason: "pause_turn"))
      stub_api(paused, failing("overloaded_error"), answer)

      expect(chat_listening).to eq("Searching. Recovered")
      expect(heard.join).to eq("Searching. Recovered")
      expect(a_request(:post, api_url)).to have_been_made.times(3)
    end

    it "doesn't retry once a search reached on_search" do
      search = { type: "server_tool_use", id: "srvtoolu_1", name: "web_search", input: { query: "luhn" } }
      stub_api(failing("overloaded_error", content: [search]), answer)

      expect { chat_listening(on_text: nil, on_search: ->(query) { heard << query }) }
        .to raise_error(Chorus::OverloadedError)
      expect(heard).to eq(["luhn"])
      expect(a_request(:post, api_url)).to have_been_made.once
    end

    it "doesn't retry a Chorus::APIError raised by the caller's own callback" do
      stub_api(answer)

      expect { chat_listening(on_text: ->(_text) { raise Chorus::ConnectionError, "mine" }) }
        .to raise_error(Chorus::ConnectionError, "mine")
      expect(a_request(:post, api_url)).to have_been_made.once
    end

    it "doesn't retry another error event" do
      stub_api(failing("invalid_request_error"), answer)

      expect { chat }.to raise_error(Chorus::APIError) { |error| expect(error.error_type).to eq("invalid_request_error") }
      expect(a_request(:post, api_url)).to have_been_made.once
    end

    it "doesn't retry when max_retries is 0" do
      stub_api(failing("overloaded_error"), answer)

      expect { chat(on: no_retries) }.to raise_error(Chorus::OverloadedError)
      expect(a_request(:post, api_url)).to have_been_made.once
    end

    it "raises the last error once max_retries retries have failed, waiting longer each time, up to 8 s" do
      stub_api(failing("overloaded_error"))
      waits = []
      allow(Kernel).to receive(:sleep) { |seconds| waits << seconds }
      allow(Kernel).to receive(:rand).and_return(0.5)

      expect { chat(on: described_class.new(api_key: "test-key", max_retries: 6)) }
        .to raise_error(Chorus::OverloadedError) { |error| expect(error.status).to eq(200) }
      expect(a_request(:post, api_url)).to have_been_made.times(7)
      expect(waits).to eq([0.4375, 0.875, 1.75, 3.5, 7.0, 7.0])
    end

    it "counts them apart from the SDK's retries before the stream opens, which each attempt still gets" do
      stub_api(failing("overloaded_error"), error_response(529, "overloaded_error"),
               error_response(529, "overloaded_error"), answer)

      expect(chat).to eq("Recovered")
      expect(a_request(:post, api_url)).to have_been_made.times(4)
    end

    it "raises at once when a retried stream fails to open, after the SDK's retries" do
      stub_api(failing("overloaded_error"), error_response(529, "overloaded_error"))

      expect { chat }.to raise_error(Chorus::OverloadedError) { |error| expect(error.status).to eq(529) }
      expect(a_request(:post, api_url)).to have_been_made.times(4)
    end

    it "reports each failed attempt's usage with the answer's, marked partial" do
      calls = []
      stub_api(failing("overloaded_error"), answer)

      chat(on: described_class.new(api_key: "test-key", on_usage: ->(call) { calls << call }))

      expect(calls).to contain_exactly(have_attributes(input_tokens: 20, output_tokens: 10, partial: true))
    end
  end

  # ADR 0023.
  describe "#chat passing on cited sources" do
    let(:heard) { [] }

    def cited(text, *citations) = { type: "text", text: text, citations: citations }

    def web(url, title)
      { type: "web_search_result_location", url: url, title: title, cited_text: "...", encrypted_index: "idx" }
    end

    def chat_citing
      client.chat(system_prompt: "Search.", messages: [{ role: "user", content: "Ruby news?" }],
                  on_source: ->(url, title) { heard << [url, title] })
    end

    it "passes each web search result the answer cites, across every round, in order" do
      first = [{ type: "thinking", thinking: "Hmm.", signature: "sig" },
               cited("Ruby 3.5 is out.", web("https://a.example", "A"), web("https://b.example", nil))]
      stub_api(stream_response(message_body(content: first, stop_reason: "pause_turn")),
               stream_response(message_body(content: [{ type: "text", text: " More. " },
                                                      cited("Yes.", web("https://c.example", "C"))])))

      expect(chat_citing).to eq("Ruby 3.5 is out. More. Yes.")
      expect(heard).to eq([["https://a.example", "A"], ["https://b.example", nil], ["https://c.example", "C"]])
    end

    it "skips other kinds of citation" do
      char = { type: "char_location", cited_text: "x", document_index: 0, document_title: "Doc",
               start_char_index: 0, end_char_index: 1, file_id: nil }
      stub_content([cited("Per the doc.", char)])

      chat_citing

      expect(heard).to be_empty
    end

    it "passes none when the call raises" do
      stub_content([cited("Sorry.", web("https://a.example", "A"))], stop_reason: "refusal")

      expect { chat_citing }.to raise_error(Chorus::RefusalError)
      expect(heard).to be_empty
    end

    it "answers without on_source" do
      stub_content([cited("Ruby 3.5 is out.", web("https://a.example", "A"))])

      expect(chat).to eq("Ruby 3.5 is out.")
    end
  end

  describe "#chat when the model declines (stop_reason: refusal)" do
    it "raises RefusalError with the category and explanation from stop_details" do
      stub_content(
        [], stop_reason: "refusal",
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
      stub_content([{ type: "text", text: "Sure, first you" }], stop_reason: "refusal")

      expect { chat }.to raise_error(Chorus::RefusalError, "The model declined the request") { |error|
        expect(error).to have_attributes(partial_text: "Sure, first you", category: nil, explanation: nil)
      }
    end
  end

  describe "#chat when the answer is cut off" do
    %w[max_tokens model_context_window_exceeded].each do |stop_reason|
      it "raises TruncatedResponseError with the partial text on #{stop_reason}" do
        stub_content([{ type: "text", text: "The three steps are: one, two" }], stop_reason: stop_reason)

        expect { chat }.to raise_error(
          Chorus::TruncatedResponseError, "The response was cut off before it finished (#{stop_reason})"
        ) { |error|
          expect(error).to have_attributes(stop_reason: stop_reason, partial_text: "The three steps are: one, two")
        }
      end
    end

    it "can be rescued as a ResponseError" do
      stub_content([], stop_reason: "max_tokens")

      expect { chat }.to raise_error(Chorus::ResponseError)
    end
  end

  describe "#chat with tools" do
    let(:web_search) { [{ type: "web_search_20260318", name: "web_search", max_uses: 5 }] }

    def chat_with_tools
      client.chat(system_prompt: "Search.", messages: [{ role: "user", content: "Ruby news?" }], tools: web_search)
    end

    def paused(text, container: "cntr_1")
      stream_response(message_body(
        content: [{ type: "text", text: text },
                  { type: "server_tool_use", id: "srvtoolu_1", name: "web_search", input: { query: "ruby" } }],
        stop_reason: "pause_turn"
      ).merge(container: container && { id: container, expires_at: "2026-12-07T20:00:00Z" }))
    end

    def finished(text, stop_reason: "end_turn")
      stream_response(message_body(content: [{ type: "text", text: text }], stop_reason: stop_reason))
    end

    def sent_bodies
      bodies = []
      expect(a_request(:post, api_url).with { |request| bodies << JSON.parse(request.body) })
        .to have_been_made.at_least_once
      bodies
    end

    it "sends the tool definitions as given" do
      stub_api(finished("Ruby 3.5 is out."))

      chat_with_tools

      expect(sent_body["tools"]).to eq([{ "type" => "web_search_20260318", "name" => "web_search", "max_uses" => 5 }])
    end

    it "leaves tools out of a request that has none" do
      stub_content([{ type: "text", text: "ok" }])

      chat

      expect(sent_body).not_to have_key("tools")
    end

    it "resumes a paused turn and joins the text of every part" do
      stub_api(paused("Let me search. "), finished("Ruby 3.5 is out."))

      expect(chat_with_tools).to eq("Let me search. Ruby 3.5 is out.")
    end

    it "resumes by sending the paused content back unchanged, with its container" do
      stub_api(paused("Let me search. "), finished("Ruby 3.5 is out."))

      chat_with_tools

      resumed = sent_bodies.last
      expect(resumed["container"]).to eq("cntr_1")
      expect(resumed["messages"]).to eq(
        [
          { "role" => "user", "content" => "Ruby news?" },
          { "role" => "assistant", "content" => [
            { "type" => "text", "text" => "Let me search. " },
            { "type" => "server_tool_use", "id" => "srvtoolu_1", "name" => "web_search",
              "input" => { "query" => "ruby" } }
          ] }
        ]
      )
    end

    it "keeps the last container id when a later paused response has none" do
      stub_api(paused("One. "), paused("Two. ", container: nil), finished("Three."))

      expect(chat_with_tools).to eq("One. Two. Three.")
      expect(sent_bodies.map { |body| body["container"] }).to eq([nil, "cntr_1", "cntr_1"])
    end

    it "gives up with TruncatedResponseError after #{described_class::MAX_RESUMES} resumes" do
      stub_api(paused("Still searching. "))

      expect { chat_with_tools }.to raise_error(Chorus::TruncatedResponseError, /pause_turn/) { |error|
        expect(error.stop_reason).to eq("pause_turn")
        expect(error.partial_text).to eq("Still searching. " * (described_class::MAX_RESUMES + 1))
      }
      expect(a_request(:post, api_url)).to have_been_made.times(described_class::MAX_RESUMES + 1)
    end

    it "still raises a refusal that comes after a resume" do
      stub_api(paused("Let me search. "), finished("", stop_reason: "refusal"))

      expect { chat_with_tools }.to raise_error(Chorus::RefusalError) { |error|
        expect(error.partial_text).to eq("Let me search. ")
      }
    end

    context "with a client tool and a tool_handler" do
      let(:ask_agent) do
        [{ name: "ask_agent", description: "Ask another agent.", strict: true,
           input_schema: { type: "object", properties: { agent: { type: "string" } },
                           required: ["agent"], additionalProperties: false } }]
      end
      let(:calls) { [] }
      let(:handler) do
        lambda do |name, input|
          calls << [name, input.to_h.transform_keys(&:to_s)]
          "answer for #{input.to_h.transform_keys(&:to_s)['agent']}"
        end
      end

      def chat_with_handler(tool_handler = handler)
        client.chat(system_prompt: "Help.", messages: [{ role: "user", content: "Explain Luhn" }],
                    tools: ask_agent, tool_handler: tool_handler)
      end

      def tool_calls(text, agents: ["coder"])
        blocks = agents.each_with_index.map do |agent, index|
          { type: "tool_use", id: "toolu_#{index + 1}", name: "ask_agent", input: { agent: agent } }
        end
        stream_response(message_body(content: [{ type: "text", text: text }, *blocks], stop_reason: "tool_use"))
      end

      it "runs each tool call through the handler and joins the text of every round" do
        stub_api(tool_calls("Let me ask. "), finished("Here it is."))

        expect(chat_with_handler).to eq("Let me ask. Here it is.")
        expect(calls).to eq([["ask_agent", { "agent" => "coder" }]])
      end

      it "sends the content back unchanged, then one tool_result per call" do
        stub_api(tool_calls("Asking both. ", agents: %w[coder web]), finished("Done."))

        chat_with_handler

        expect(sent_bodies.last["messages"]).to eq(
          [
            { "role" => "user", "content" => "Explain Luhn" },
            { "role" => "assistant", "content" => [
              { "type" => "text", "text" => "Asking both. " },
              { "type" => "tool_use", "id" => "toolu_1", "name" => "ask_agent", "input" => { "agent" => "coder" } },
              { "type" => "tool_use", "id" => "toolu_2", "name" => "ask_agent", "input" => { "agent" => "web" } }
            ] },
            { "role" => "user", "content" => [
              { "type" => "tool_result", "tool_use_id" => "toolu_1", "content" => "answer for coder" },
              { "type" => "tool_result", "tool_use_id" => "toolu_2", "content" => "answer for web" }
            ] }
          ]
        )
      end

      it "sends a ToolError back as an error result, and carries on" do
        stub_api(tool_calls("Let me ask. "), finished("I'll answer alone."))

        failing = ->(_name, _input) { raise Chorus::ToolError, "No more handoffs" }

        expect(chat_with_handler(failing)).to eq("Let me ask. I'll answer alone.")
        expect(sent_bodies.last["messages"].last).to eq(
          "role" => "user",
          "content" => [{ "type" => "tool_result", "tool_use_id" => "toolu_1", "content" => "No more handoffs",
                          "is_error" => true }]
        )
      end

      it "gives up with TruncatedResponseError after #{described_class::MAX_TOOL_ROUNDS} rounds" do
        stub_api(tool_calls("Again. "))

        expect { chat_with_handler }.to raise_error(Chorus::TruncatedResponseError, /tool_use/) { |error|
          expect(error.stop_reason).to eq("tool_use")
          expect(error.partial_text).to eq("Again. " * (described_class::MAX_TOOL_ROUNDS + 1))
        }
        expect(a_request(:post, api_url)).to have_been_made.times(described_class::MAX_TOOL_ROUNDS + 1)
      end

      it "ends the answer at a tool call when no handler is given" do
        stub_api(tool_calls("Let me ask. "))

        result = client.chat(system_prompt: "Help.", messages: [{ role: "user", content: "Explain Luhn" }],
                             tools: ask_agent)

        expect(result).to eq("Let me ask. ")
        expect(a_request(:post, api_url)).to have_been_made.once
      end

      it "resumes a pause and runs tools in the same turn" do
        stub_api(paused("Searching. "), tool_calls("Asking. "), finished("Done."))

        expect(chat_with_handler).to eq("Searching. Asking. Done.")
      end

      it "streams the text of every round, across a resume and a tool round" do
        stub_api(paused("Searching. "), tool_calls("Asking. "), finished("Done."))
        fragments = []

        client.chat(system_prompt: "Help.", messages: [{ role: "user", content: "Explain Luhn" }],
                    tools: ask_agent, tool_handler: handler, on_text: ->(text) { fragments << text })

        expect(fragments.join).to eq("Searching. Asking. Done.")
      end

      # ADR 0018: after a fallback partway through, what the declined model
      # started can't be sent back, nor run.
      context "when a fallback happened partway through the response" do
        def search(id) = { type: "server_tool_use", id: id, name: "web_search", input: { query: "luhn" } }

        before do
          content = [
            { type: "thinking", thinking: "Declined thought.", signature: "sig1" },
            { type: "text", text: "Let me " },
            { type: "tool_use", id: "toolu_0", name: "ask_agent", input: { agent: "web" } },
            search("srvtoolu_1"),
            search("srvtoolu_2"),
            { type: "web_search_tool_result", tool_use_id: "srvtoolu_2", content: [] },
            { type: "fallback", from: { model: "claude-opus-5-5" }, to: { model: "claude-opus-4-8" } },
            { type: "thinking", thinking: "New thought.", signature: "sig2" },
            { type: "text", text: "ask. " },
            { type: "tool_use", id: "toolu_1", name: "ask_agent", input: { agent: "coder" } }
          ]
          stub_api(stream_response(message_body(content: content, stop_reason: "tool_use")), finished("Done."))
        end

        it "runs only the tool calls made after the fallback" do
          expect(chat_with_handler).to eq("Let me ask. Done.")
          expect(calls).to eq([["ask_agent", { "agent" => "coder" }]])
        end

        it "drops the declined thinking, tool calls and unanswered searches, keeping the fallback block in place" do
          chat_with_handler

          echoed = sent_bodies.last["messages"][1]["content"]
          expect(echoed.map { |block| block["type"] }).to eq(
            %w[text server_tool_use web_search_tool_result fallback thinking text tool_use]
          )
          expect(echoed.values_at(1, 4, 6).map { |block| block["id"] || block["signature"] })
            .to eq(%w[srvtoolu_2 sig2 toolu_1])
        end
      end
    end
  end

  # ADR 0015.
  describe "#chat usage" do
    let(:calls) { [] }
    let(:client) { described_class.new(api_key: "test-key", on_usage: ->(call) { calls << call }) }
    let(:text) { [{ type: "text", text: "Hi" }] }

    def call_with(**counts)
      Chorus::Usage::Call.new(purpose: :agent, agent: nil, model: "claude-opus-5-5", input_tokens: 0, output_tokens: 0,
                              cache_creation_input_tokens: 0, cache_read_input_tokens: 0,
                              web_search_requests: 0, web_fetch_requests: 0, **counts)
    end

    it "reports the call's tokens to on_usage, with its purpose and agent" do
      stub_content(text, usage: { input_tokens: 120, output_tokens: 30, cache_creation_input_tokens: 7,
                                  cache_read_input_tokens: 90 })

      client.chat(system_prompt: "You route.", messages: [{ role: "user", content: "Hi" }],
                  purpose: :router, agent: :coder)

      expect(calls).to eq([call_with(purpose: :router, agent: :coder, input_tokens: 120, output_tokens: 30,
                                     cache_creation_input_tokens: 7, cache_read_input_tokens: 90)])
    end

    it "counts a call as an agent's, with no agent, by default" do
      stub_content(text)
      chat(on: client)

      expect(calls).to eq([call_with(input_tokens: 10, output_tokens: 5)])
    end

    it "adds the call to the open Chorus::Usage scope" do
      stub_content(text)

      usage = Chorus::Usage.collect { chat(on: client) }

      expect(usage.calls).to eq([call_with(input_tokens: 10, output_tokens: 5)])
    end

    it "adds up every request of a resumed turn, with its web searches" do
      paused = { input_tokens: 100, output_tokens: 20,
                 server_tool_use: { web_search_requests: 2, web_fetch_requests: 1 } }
      done = { input_tokens: 150, output_tokens: 40,
               server_tool_use: { web_search_requests: 1, web_fetch_requests: 0 } }
      stub_api(stream_response(message_body(content: text, stop_reason: "pause_turn", usage: paused)),
               stream_response(message_body(content: text, usage: done)))

      chat(on: client)

      expect(calls).to eq([call_with(input_tokens: 250, output_tokens: 60, web_search_requests: 3,
                                     web_fetch_requests: 1)])
    end

    it "counts each model of a fallback separately, from usage.iterations" do
      iteration = { cache_creation: nil, cache_creation_input_tokens: 0, cache_read_input_tokens: 0 }
      usage = {
        input_tokens: 999, output_tokens: 999, server_tool_use: { web_search_requests: 1, web_fetch_requests: 0 },
        iterations: [
          iteration.merge(type: "message", model: "claude-opus-5-5", input_tokens: 40, output_tokens: 2),
          iteration.merge(type: "compaction", input_tokens: 5, output_tokens: 1),
          iteration.merge(type: "fallback_message", model: "claude-opus-4-8", input_tokens: 60, output_tokens: 25)
        ]
      }
      stub_api(stream_response(message_body(content: text, usage: usage, model: "claude-opus-4-8")))

      chat(on: client)

      expect(calls).to eq([call_with(input_tokens: 40, output_tokens: 2),
                           call_with(model: "claude-opus-4-8", input_tokens: 65, output_tokens: 26,
                                     web_search_requests: 1)])
    end

    it "reports a call that then raises, such as a refusal" do
      stub_content(text, stop_reason: "refusal")

      expect { chat(on: client) }.to raise_error(Chorus::RefusalError)
      expect(calls).to eq([call_with(input_tokens: 10, output_tokens: 5)])
    end

    it "reports nothing for a request that failed" do
      stub_api(error_response(400, "invalid_request_error"))

      expect { chat(on: client) }.to raise_error(Chorus::APIError)
      expect(calls).to be_empty
    end

    # ADR 0021. message_start reports the input and a first output count;
    # message_delta, at the end, the final counts. Not retried here; see
    # "#chat retrying a stream that fails partway through".
    context "when a stream fails partway through" do
      let(:client) do
        described_class.new(api_key: "test-key", max_retries: 0, on_usage: ->(call) { calls << call })
      end

      def start_usage
        { input_tokens: 120, output_tokens: 1, cache_creation_input_tokens: 7, cache_read_input_tokens: 90 }
      end

      def final_usage
        start_usage.merge(output_tokens: 30, server_tool_use: { web_search_requests: 1, web_fetch_requests: 0 })
      end

      def started
        call_with(input_tokens: 120, output_tokens: 1, cache_creation_input_tokens: 7, cache_read_input_tokens: 90,
                  partial: true)
      end

      def failing(error: nil)
        stream_response(message_body(content: text, usage: final_usage), error: error, start_usage: start_usage)
      end

      def overloaded = { type: "overloaded_error", message: "Overloaded" }

      it "reports what the stream reported before an error event, marked partial" do
        stub_api(failing(error: overloaded))

        expect { chat(on: client) }.to raise_error(Chorus::OverloadedError)
        expect(calls).to eq([started])
      end

      it "takes the final counts of a message_delta that came before the failure" do
        response = failing
        error = "event: error\ndata: #{JSON.generate(type: 'error', error: overloaded)}\n\n"
        stub_api(response.merge(body: response[:body].sub("event: message_stop", "#{error}event: message_stop")))

        expect { chat(on: client) }.to raise_error(Chorus::OverloadedError)
        expect(calls).to eq([started.with(output_tokens: 30, web_search_requests: 1)])
      end

      it "reports a stream that ends before the message does" do
        response = failing
        stub_api(response.merge(body: response[:body].sub(/event: message_delta.*/m, "")))

        expect { chat(on: client) }.to raise_error(Chorus::ConnectionError)
        expect(calls).to eq([started])
      end

      it "reports a stream ended by an exception from the caller's code" do
        stub_api(failing)
        disconnected = Class.new(StandardError)

        expect do
          client.chat(system_prompt: "Hi.", messages: [{ role: "user", content: "Hi" }],
                      on_text: ->(_text) { raise disconnected })
        end.to raise_error(disconnected)
        expect(calls).to eq([started])
      end

      it "adds it to the call's earlier responses, for the same model" do
        stub_api(stream_response(message_body(content: text, stop_reason: "pause_turn",
                                              usage: { input_tokens: 100, output_tokens: 20 })),
                 failing(error: overloaded))

        expect { chat(on: client) }.to raise_error(Chorus::OverloadedError)
        expect(calls).to eq([started.with(input_tokens: 220, output_tokens: 21)])
      end

      it "counts it in the open Chorus::Usage scope" do
        stub_api(failing(error: overloaded))

        usage = Chorus::Usage.collect do
          chat(on: client)
        rescue Chorus::OverloadedError
          nil
        end

        expect(usage.calls).to eq([started])
      end
    end

    it "takes on_usage from Chorus.configure" do
      Chorus.configure { |config| config.on_usage = ->(call) { calls << call } }
      stub_content(text)

      chat(on: described_class.new(api_key: "test-key"))

      expect(calls.size).to eq(1)
    end
  end

  describe "#chat when the API call fails" do
    let(:ok) { stream_response(message_body(content: [{ type: "text", text: "Recovered" }])) }

    it "retries an overloaded (529) response and returns the answer once it succeeds" do
      stub_api(error_response(529, "overloaded_error"), ok)

      expect(chat).to eq("Recovered")
      expect(a_request(:post, api_url)).to have_been_made.twice
    end

    it "retries a server error (500)" do
      stub_api(error_response(500, "api_error"), ok)

      expect(chat).to eq("Recovered")
    end

    it "raises RateLimitError after 1 attempt + 2 retries of a 429" do
      stub_api(error_response(429, "rate_limit_error"))

      expect { chat }.to raise_error(Chorus::RateLimitError) { |error|
        expect(error).to have_attributes(status: 429, error_type: "rate_limit_error")
        expect(error.cause).to be_a(Anthropic::Errors::RateLimitError)
      }
      expect(a_request(:post, api_url)).to have_been_made.times(3)
    end

    it "raises OverloadedError when 529s outlast the retries" do
      stub_api(error_response(529, "overloaded_error"))

      expect { chat }.to raise_error(Chorus::OverloadedError) { |error| expect(error.status).to eq(529) }
    end

    it "raises ConnectionError when the connection keeps timing out" do
      stub_request(:post, api_url).to_timeout

      expect { chat }.to raise_error(Chorus::ConnectionError, /\AAnthropic API error \(no response\): /) { |error|
        expect(error).to have_attributes(status: nil, error_type: nil)
      }
      expect(a_request(:post, api_url)).to have_been_made.times(3)
    end

    it "fails at once on a 400, without retrying" do
      stub_api(error_response(400, "invalid_request_error"))

      message = /\AAnthropic API error \(400\): .*invalid_request_error happened/
      expect { chat }.to raise_error(Chorus::APIError, message) { |error|
        expect(error).to have_attributes(class: Chorus::APIError, status: 400, error_type: "invalid_request_error")
      }
      expect(a_request(:post, api_url)).to have_been_made.once
    end

    { 401 => "authentication_error", 403 => "permission_error" }.each do |status, type|
      it "raises AuthenticationError at once on a #{status}" do
        stub_api(error_response(status, type))

        expect { chat }.to raise_error(Chorus::AuthenticationError) { |error| expect(error.status).to eq(status) }
        expect(a_request(:post, api_url)).to have_been_made.once
      end
    end

    it "leaves error_type nil when the error body names none" do
      stub_api({ status: 500, body: "<html>Bad gateway</html>", headers: { "content-type" => "text/html" } })

      expect { chat(on: described_class.new(api_key: "test-key", max_retries: 0)) }
        .to raise_error(Chorus::APIError) { |error| expect(error).to have_attributes(status: 500, error_type: nil) }
    end

    it "does not retry when max_retries is 0" do
      stub_api(error_response(529, "overloaded_error"))
      no_retries = described_class.new(api_key: "test-key", max_retries: 0)

      expect { chat(on: no_retries) }.to raise_error(Chorus::OverloadedError)
      expect(a_request(:post, api_url)).to have_been_made.once
    end
  end

  describe "with settings from Chorus.configure" do
    before do
      Chorus.configure do |config|
        config.api_key = "configured-key"
        config.model = "claude-sonnet-5-5"
        config.effort = "high"
        config.fallbacks = false
        config.max_tokens = 32_000
        config.max_retries = 4
        config.timeout = 120
      end
      stub_content([{ type: "text", text: "ok" }])
    end

    it "sends the configured model, effort, max_tokens and fallbacks setting" do
      chat(on: described_class.new)

      expect(sent_body).to include("model" => "claude-sonnet-5-5", "output_config" => { "effort" => "high" },
                                   "max_tokens" => 32_000)
      expect(sent_body).not_to have_key("fallbacks")
    end

    it "passes the configured key, retries and timeout to the SDK client" do
      allow(Anthropic::Client).to receive(:new).and_call_original

      described_class.new

      expect(Anthropic::Client).to have_received(:new).with(api_key: "configured-key", max_retries: 4, timeout: 120)
    end

    it "lets arguments to .new override the configuration" do
      chat(on: described_class.new(model: "claude-haiku-4-5", effort: nil, fallbacks: true))

      expect(sent_body).to include("model" => "claude-haiku-4-5", "fallbacks" => "default")
      expect(sent_body).not_to have_key("output_config")
    end

    it "counts a configured key as credentials, with nothing in the environment" do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("ANTHROPIC_API_KEY").and_return(nil)
      allow(Anthropic::Credentials).to receive(:default_credentials).and_return(nil)

      expect { described_class.new }.not_to raise_error
    end

    it "rejects an invalid configured effort when the client is created" do
      Chorus.configure { |config| config.effort = "extreme" }

      expect { described_class.new }.to raise_error(ArgumentError, /got "extreme"/)
    end
  end

  describe ".new" do
    it "passes the retry and timeout settings to the SDK client" do
      allow(Anthropic::Client).to receive(:new).and_call_original

      described_class.new(api_key: "test-key", max_retries: 5, timeout: 30)

      expect(Anthropic::Client).to have_received(:new).with(api_key: "test-key", max_retries: 5, timeout: 30)
    end

    it "defaults to the SDK's 2 retries and 600 s timeout" do
      allow(Anthropic::Client).to receive(:new).and_call_original

      described_class.new(api_key: "test-key")

      expect(Anthropic::Client).to have_received(:new).with(api_key: "test-key", max_retries: 2, timeout: 600.0)
    end

    it "rejects an unknown effort level" do
      expect { described_class.new(api_key: "test-key", effort: "extreme") }.to raise_error(
        ArgumentError, "effort must be one of low, medium, high, xhigh, max or nil, got \"extreme\""
      )
    end

    [0, -1, 1.5, "64000", nil].each do |bad|
      it "rejects a max_tokens of #{bad.inspect}" do
        expect { described_class.new(api_key: "test-key", max_tokens: bad) }.to raise_error(
          ArgumentError, "max_tokens must be a positive Integer, got #{bad.inspect}"
        )
      end
    end

    it "rejects an empty API key" do
      expect { described_class.new(api_key: "") }.to raise_error(Chorus::MissingAPIKeyError)
    end

    context "without an explicit api_key" do
      before do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("ANTHROPIC_API_KEY").and_return(nil)
        allow(Anthropic::Credentials).to receive(:default_credentials).and_return(nil)
      end

      it "raises MissingAPIKeyError when no credentials can be found" do
        expect { described_class.new }.to raise_error(Chorus::MissingAPIKeyError, /ANTHROPIC_API_KEY/)
      end

      it "uses ANTHROPIC_API_KEY from the environment" do
        allow(ENV).to receive(:[]).with("ANTHROPIC_API_KEY").and_return("env-key")

        expect { described_class.new }.not_to raise_error
      end

      it "accepts other credentials the SDK can find, such as an `ant auth login` profile" do
        profile = Anthropic::Credentials::CredentialResult.new(
          provider: Anthropic::Credentials::StaticToken.new("profile-token")
        )
        allow(Anthropic::Credentials).to receive(:default_credentials).and_return(profile)

        expect { described_class.new }.not_to raise_error
      end
    end
  end
end
