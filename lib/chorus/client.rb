# frozen_string_literal: true

require "net/http"
require "json"
require "uri"

module Chorus
  # Raised when ANTHROPIC_API_KEY is not set in the environment.
  class MissingAPIKeyError < StandardError
    def initialize(msg = "ANTHROPIC_API_KEY is not set. Export it before using Chorus.")
      super
    end
  end

  # Raised when the Anthropic API returns a non-2xx response.
  class APIError < StandardError; end

  # Thin wrapper around the Anthropic Messages API. This is the ONLY class in
  # Chorus allowed to perform HTTP calls — every agent goes through it.
  class Client
    API_URL = "https://api.anthropic.com/v1/messages"
    ANTHROPIC_VERSION = "2023-06-01"
    DEFAULT_MODEL = "claude-opus-4-8"
    DEFAULT_MAX_TOKENS = 4096

    # @param api_key [String, nil] Anthropic API key. Defaults to ENV["ANTHROPIC_API_KEY"].
    # @param model [String] model id to use for every call made by this client.
    def initialize(api_key: ENV.fetch("ANTHROPIC_API_KEY", nil), model: DEFAULT_MODEL)
      raise MissingAPIKeyError if api_key.nil? || api_key.empty?

      @api_key = api_key
      @model = model
    end

    # Sends a single-turn (or multi-turn) request to the Messages API.
    #
    # @param system_prompt [String] the system prompt describing the agent's role.
    # @param messages [Array<Hash>] conversation turns, each `{role:, content:}`.
    # @param max_tokens [Integer] maximum tokens to generate.
    # @return [String] the text of Claude's response.
    def chat(system_prompt:, messages:, max_tokens: DEFAULT_MAX_TOKENS)
      response = post_message(system_prompt: system_prompt, messages: messages, max_tokens: max_tokens)
      extract_text(response)
    end

    private

    def post_message(system_prompt:, messages:, max_tokens:)
      uri = URI(API_URL)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true

      request = build_request(uri, system_prompt: system_prompt, messages: messages, max_tokens: max_tokens)
      response = http.request(request)

      # The interpolated error message is clearer on one line than split
      # across a modifier-if, even though it runs right up against the
      # line-length limit.
      # rubocop:disable-next Style/IfUnlessModifier
      unless response.is_a?(Net::HTTPSuccess)
        raise APIError, "Anthropic API error (#{response.code}): #{response.body}"
      end

      JSON.parse(response.body)
    end

    def build_request(uri, system_prompt:, messages:, max_tokens:)
      request = Net::HTTP::Post.new(uri)
      request["Content-Type"] = "application/json"
      request["x-api-key"] = @api_key
      request["anthropic-version"] = ANTHROPIC_VERSION
      request.body = JSON.generate(
        model: @model,
        max_tokens: max_tokens,
        system: system_prompt,
        messages: messages
      )
      request
    end

    # Joins every `text` block of the response, in order, with no separator.
    #
    # A response can hold several text blocks: with citations enabled the
    # answer is split at each cited span ("According to the document, " /
    # "the grass is green" / " and " / ...), and server tools interleave text
    # with tool-result blocks. The blocks carry their own whitespace, so
    # plain concatenation is the documented way to rebuild the answer —
    # taking only the first block would silently truncate it (#8). Non-text
    # blocks (thinking, tool use/results) are skipped.
    def extract_text(response)
      response.fetch("content", [])
              .select { |block| block["type"] == "text" }
              .sum("") { |block| block["text"] }
    end
  end
end
