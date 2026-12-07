# frozen_string_literal: true

# A small chat API built on Chorus, served by Sinatra on Puma.
# See README.md in this directory to run it.
#
#   POST /conversations                -> 201 {"id": "..."}
#   POST /conversations/:id/messages   {"message": "..."}
#                                      -> 200 {"agent": "coder", "response": "..."}
#   GET  /conversations/:id            -> 200 {"messages": [...]}
#
# How the Chorus objects are shared (see ADR 0005):
# - One Chorus::Client for the whole process. Every conversation and every
#   Puma thread uses it.
# - One Chorus::Orchestrator per conversation, so each has its own context.
#   Two requests on the same conversation can run at once: both are
#   answered, and neither question gets mixed up with the other's reply.

require "json"
require "securerandom"
require "sinatra/base"
require "chorus"

class ChorusChat < Sinatra::Base
  # Conversations live in this process's memory, behind a lock because Puma
  # serves requests on several threads. They are lost on restart and not
  # shared between Puma workers. For that you need a persistent store,
  # which is what issue #18 is about.
  class Conversations
    def initialize(client)
      @client = client
      @orchestrators = {}
      @lock = Mutex.new
    end

    # @return [String] the new conversation's id
    def create
      id = SecureRandom.uuid
      orchestrator = Chorus::Orchestrator.new(client: @client)
      @lock.synchronize { @orchestrators[id] = orchestrator }
      id
    end

    # @return [Chorus::Orchestrator, nil]
    def find(id)
      @lock.synchronize { @orchestrators[id] }
    end
  end

  # Return errors as JSON from the routes below; never as HTML pages.
  set :show_exceptions, false
  set :raise_errors, false

  # @param conversations [Conversations] where conversations are kept.
  #   Specs pass one built on a stub client; by default it uses a real
  #   Chorus::Client, configured by Chorus.configure (see config.ru).
  def initialize(app = nil, conversations: nil)
    super(app)
    @conversations = conversations || Conversations.new(Chorus::Client.new)
  end

  before { content_type :json }

  post "/conversations" do
    status 201
    { id: @conversations.create }.to_json
  end

  get "/conversations/:id" do
    messages = find_conversation.context.full_history.map do |message|
      { role: message.role, agent: message.agent, content: message.content }
    end
    { messages: messages }.to_json
  end

  post "/conversations/:id/messages" do
    orchestrator = find_conversation
    message = parse_message

    # Blocks this Puma thread until the model answers; other requests keep
    # being served on the other threads meanwhile.
    orchestrator.handle(message).to_json
  rescue Chorus::ResponseError => e
    # A refusal or a cut-off answer. Nothing was recorded, so the client can
    # rephrase or simply retry.
    fail_with 422, e.message, stop_reason: e.stop_reason
  rescue Chorus::RateLimitError, Chorus::OverloadedError, Chorus::ConnectionError => e
    # Still failing after the SDK's own retries; worth trying again later.
    fail_with 503, e.message
  rescue Chorus::APIError => e
    fail_with 502, e.message
  end

  helpers do
    def find_conversation
      @conversations.find(params[:id]) || fail_with(404, "No conversation #{params[:id]}")
    end

    # @return [String] the "message" field of the JSON request body
    def parse_message
      # Rack may already have read the body (e.g. to parse it as a form).
      request.body.rewind if request.body.respond_to?(:rewind)
      body = JSON.parse(request.body.read)
      message = body["message"] if body.is_a?(Hash)
      return message if message.is_a?(String) && !message.strip.empty?

      fail_with 400, 'Send a JSON body like {"message": "..."}'
    rescue JSON::ParserError
      fail_with 400, "The request body is not valid JSON"
    end

    def fail_with(code, error, **details)
      halt code, { error: error, **details }.to_json
    end
  end
end
