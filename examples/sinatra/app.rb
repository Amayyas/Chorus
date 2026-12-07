# frozen_string_literal: true

# A small chat API built on Chorus, served by Sinatra on Puma.
# See README.md in this directory to run it.
#
#   POST /conversations                -> 201 {"id": "..."}
#   POST /conversations/:id/messages   {"message": "..."}
#                                      -> 200 {"agent": "coder", "response": "..."}
#   GET  /conversations/:id            -> 200 {"messages": [...]}
#
# How the Chorus objects are used:
# - One Chorus::Client for the whole process, shared by every request and
#   every Puma thread (ADR 0005).
# - Conversations are saved through the store set in config.ru (ADR 0008),
#   so they survive restarts and every Puma worker sees them. Each request
#   builds its own Chorus::Orchestrator for its conversation, which loads
#   the history saved so far (one small file read) and saves the new
#   exchange once the agent has answered.

require "json"
require "securerandom"
require "sinatra/base"
require "chorus"

class ChorusChat < Sinatra::Base
  # Return errors as JSON from the routes below; never as HTML pages.
  set :show_exceptions, false
  set :raise_errors, false

  # @param client [Chorus::Client, nil] shared by every request. Specs pass
  #   a stub; by default a real one, configured by Chorus.configure (see
  #   config.ru).
  def initialize(app = nil, client: nil)
    super(app)
    @client = client || Chorus::Client.new
  end

  before { content_type :json }

  # Hands out a fresh id. Nothing is saved until the first message.
  post "/conversations" do
    status 201
    { id: SecureRandom.uuid }.to_json
  end

  get "/conversations/:id" do
    messages = Chorus::Context.new(conversation_id: conversation_id).full_history.map do |message|
      { role: message.role, agent: message.agent, content: message.content }
    end
    { messages: messages }.to_json
  end

  post "/conversations/:id/messages" do
    orchestrator = Chorus::Orchestrator.new(client: @client, conversation_id: conversation_id)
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
    # The FileStore only accepts ids that can't point outside its directory.
    def conversation_id
      id = params[:id]
      return id if Chorus::Stores::FileStore::ID_FORMAT.match?(id)

      fail_with 400, "Conversation ids are 1-128 letters, digits, _ or -"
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
