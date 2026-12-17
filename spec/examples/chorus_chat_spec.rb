# frozen_string_literal: true

require "rack/test"
require "tmpdir"
require_relative "../../examples/sinatra/app"

# Keeps examples/sinatra working: drives the app through Rack, with a stub
# client in place of the API and conversations saved to a temporary
# directory, as config.ru does for real.
RSpec.describe ChorusChat do
  include Rack::Test::Methods

  let(:client) { instance_double(Chorus::Client) }
  let(:app) { described_class.new(client: client) }
  let(:tmpdir) { Dir.mktmpdir("chorus-chat") }

  after { FileUtils.rm_rf(tmpdir) }

  before do
    Chorus.configure { |config| config.store = Chorus::Stores::FileStore.new(tmpdir) }
    # In development Sinatra only answers requests for localhost; Rack::Test
    # defaults to example.org.
    header "Host", "localhost"
    allow(client).to receive(:chat) { |messages:, **| "Answer to: #{messages.last[:content]}" }
  end

  def json
    JSON.parse(last_response.body)
  end

  def start_conversation
    post "/conversations"
    json.fetch("id")
  end

  def post_json(path, body)
    post path, body, "CONTENT_TYPE" => "application/json"
  end

  def send_message(id, message)
    post_json "/conversations/#{id}/messages", { message: message }.to_json
  end

  it "starts a conversation" do
    post "/conversations"

    expect(last_response.status).to eq(201)
    expect(json["id"]).to match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/)
  end

  it "routes a message to an agent and returns its answer" do
    send_message(start_conversation, "There's a bug in my sort function")

    expect(last_response).to be_ok
    expect(last_response.content_type).to start_with("application/json")
    expect(json).to include("agent" => "coder", "response" => "Answer to: There's a bug in my sort function")
    expect(json["usage"]).to include("input_tokens" => 0, "output_tokens" => 0, "calls" => [])
  end

  it "gives each conversation its own context" do
    first = start_conversation
    second = start_conversation
    send_message(first, "There's a bug in my sort function")
    send_message(second, "Now fix the bug in my parser")

    expect(client).to have_received(:chat).with(
      system_prompt: anything, messages: [{ role: "user", content: "Now fix the bug in my parser" }], agent: :coder,
      on_source: instance_of(Proc)
    )
  end

  it "lists a conversation's messages" do
    id = start_conversation
    send_message(id, "What is the capital of France?")
    get "/conversations/#{id}"

    expect(json["messages"]).to eq(
      [
        { "role" => "user", "agent" => nil, "content" => "What is the capital of France?" },
        { "role" => "assistant", "agent" => "research", "content" => "Answer to: What is the capital of France?" }
      ]
    )
  end

  # Each request builds its own orchestrator, so the second message can only
  # see the first through the store: exactly what survives a restart.
  it "saves each conversation, so later requests continue it" do
    id = start_conversation
    send_message(id, "There's a bug in my sort function")
    send_message(id, "Now add tests for the code")

    expect(client).to have_received(:chat).with(
      system_prompt: anything,
      messages: [
        { role: "user", content: "There's a bug in my sort function" },
        { role: "assistant", content: "Answer to: There's a bug in my sort function" },
        { role: "user", content: "Now add tests for the code" }
      ],
      agent: :coder, on_source: instance_of(Proc)
    )
    expect(File.readlines(File.join(tmpdir, "#{id}.jsonl")).size).to eq(2)
  end

  it "lists no messages for a conversation with none yet" do
    get "/conversations/#{start_conversation}"

    expect(json["messages"]).to eq([])
  end

  it "answers 400 for a conversation id that isn't valid" do
    send_message("bad.id", "Hello")

    expect(last_response.status).to eq(400)
    expect(json["error"]).to include("Conversation ids are")
  end

  it "answers 400 when the body is not valid JSON" do
    post_json "/conversations/#{start_conversation}/messages", "message=hi"

    expect(last_response.status).to eq(400)
    expect(json["error"]).to include("not valid JSON")
  end

  [{ text: "hi" }, { message: "  " }, ["message"]].each do |body|
    it "answers 400 for #{body.to_json}" do
      post_json "/conversations/#{start_conversation}/messages", body.to_json

      expect(last_response.status).to eq(400)
      expect(json["error"]).to include('{"message": "..."}')
    end
  end

  {
    Chorus::RefusalError.new(partial_text: "", category: "cyber") => [422, "refusal"],
    Chorus::TruncatedResponseError.new(stop_reason: "max_tokens", partial_text: "Th") => [422, "max_tokens"],
    Chorus::OverloadedError.new("overloaded", status: 529) => [503, nil],
    Chorus::RateLimitError.new("rate limited", status: 429) => [503, nil],
    Chorus::ConnectionError.new("timed out") => [503, nil],
    Chorus::APIError.new("bad request", status: 400) => [502, nil]
  }.each do |error, (status, stop_reason)|
    it "answers #{status} when the agent raises #{error.class.name.split('::').last}" do
      id = start_conversation
      allow(client).to receive(:chat).and_raise(error)
      send_message(id, "Hello")

      expect(last_response.status).to eq(status)
      expect(json).to include("error" => error.message)
      expect(json["stop_reason"]).to eq(stop_reason)
    end
  end

  it "records nothing when the agent fails, so the message can be retried" do
    id = start_conversation
    allow(client).to receive(:chat).and_raise(Chorus::OverloadedError.new("overloaded"))
    send_message(id, "Hello")
    get "/conversations/#{id}"

    expect(json["messages"]).to eq([])
  end

  # ADR 0018.
  describe "POST /conversations/:id/messages/stream" do
    before do
      allow(client).to receive(:chat) do |on_text:, **|
        on_text.call("Check the ")
        on_text.call("loop bound.")
        "Check the loop bound."
      end
    end

    def stream_message(id, message)
      post_json "/conversations/#{id}/messages/stream", { message: message }.to_json
    end

    # [[event name, data], ...]
    def server_events
      last_response.body.split("\n\n").map do |event|
        name, data = event.lines.map { |line| line.chomp.split(": ", 2).last }
        [name, JSON.parse(data)]
      end
    end

    it "streams the answer as it's written, then the result, and saves the exchange" do
      id = start_conversation
      stream_message(id, "There's a bug in my sort function")

      expect(last_response).to be_ok
      expect(last_response.content_type).to start_with("text/event-stream")
      expect(server_events.first(2))
        .to eq([["text", { "text" => "Check the " }], ["text", { "text" => "loop bound." }]])
      expect(server_events.last).to match(
        ["done", hash_including("agent" => "coder", "response" => "Check the loop bound.")]
      )
      get "/conversations/#{id}"
      expect(json["messages"].last).to include("content" => "Check the loop bound.")
    end

    it "sends a search event as the agent searches the web (ADR 0020)" do
      allow(client).to receive(:chat) do |on_text:, on_search:, **|
        on_search.call("ruby 3.5")
        on_text.call("It's out.")
        "It's out."
      end
      stream_message(start_conversation, "What's the latest news on Ruby?")

      expect(server_events.first(2))
        .to eq([["search", { "query" => "ruby 3.5", "agent" => "web" }], ["text", { "text" => "It's out." }]])
    end

    it "ends with an error event, with the status /messages would answer with, and saves nothing" do
      id = start_conversation
      allow(client).to receive(:chat) do |on_text:, **|
        on_text.call("Check the ")
        raise Chorus::OverloadedError, "overloaded"
      end
      stream_message(id, "There's a bug in my sort function")

      expect(server_events).to eq([["text", { "text" => "Check the " }],
                                   ["error", { "error" => "overloaded", "status" => 503 }]])
      get "/conversations/#{id}"
      expect(json["messages"]).to eq([])
    end

    it "answers 400 as JSON, before any stream, for a body that isn't valid" do
      post_json "/conversations/#{start_conversation}/messages/stream", "message=hi"

      expect(last_response.status).to eq(400)
      expect(json["error"]).to include("not valid JSON")
    end
  end
end
