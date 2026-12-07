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

  # Raised when the API call succeeded (HTTP 200) but did not produce a
  # complete answer. Rescue this to handle every such case at once.
  class ResponseError < StandardError
    # @return [String] the response's `stop_reason`, e.g. "refusal" or "max_tokens"
    attr_reader :stop_reason

    # @return [String] whatever text the response did contain (may be empty).
    #   Not a usable answer: it was cut off or declined part-way.
    attr_reader :partial_text

    # @param message [String]
    # @param stop_reason [String]
    # @param partial_text [String]
    def initialize(message, stop_reason:, partial_text:)
      super(message)
      @stop_reason = stop_reason
      @partial_text = partial_text
    end
  end

  # Raised when the model declined the request (`stop_reason: "refusal"`). This
  # can happen before any output or part-way through; either way the text is
  # not an answer.
  class RefusalError < ResponseError
    # @return [String, nil] the refusal category from `stop_details`, e.g.
    #   "cyber"; nil when the API doesn't give one
    attr_reader :category

    # @return [String, nil] the API's explanation from `stop_details`, if any
    attr_reader :explanation

    # @param stop_details [Hash, nil] the response's `stop_details`, which the
    #   API documents as informational and possibly null
    # @param partial_text [String]
    def initialize(stop_details:, partial_text:)
      details = stop_details || {}
      @category = details["category"]
      @explanation = details["explanation"]
      super("The model declined the request#{" (#{@category})" if @category}",
            stop_reason: "refusal", partial_text: partial_text)
    end
  end

  # Raised when the answer was cut off before it finished: it hit `max_tokens`
  # or ran out of context window.
  class TruncatedResponseError < ResponseError
    # @param stop_reason [String] "max_tokens" or "model_context_window_exceeded"
    # @param partial_text [String]
    def initialize(stop_reason:, partial_text:)
      super("The response was cut off before it finished (#{stop_reason})",
            stop_reason: stop_reason, partial_text: partial_text)
    end
  end

  # Thin wrapper around the Anthropic Messages API. This is the ONLY class in
  # Chorus allowed to perform HTTP calls — every agent goes through it.
  class Client
    API_URL = "https://api.anthropic.com/v1/messages"
    # Nothing Chorus sends is affected by this version's breaking changes (no
    # sampling parameters, no documents in assistant turns, no cited text
    # blocks in user turns — see #54 and Context#slice_for).
    ANTHROPIC_VERSION = "2026-10-21"
    DEFAULT_MODEL = "claude-opus-4-8"
    DEFAULT_MAX_TOKENS = 4096

    # Seconds to wait for the response. Net::HTTP's default (60) is too short
    # for a model that thinks before answering; this matches the 10-minute
    # default of Anthropic's official SDKs. Retries/backoff are #6.
    READ_TIMEOUT = 600

    # Stop reasons that mean the answer was cut off rather than finished.
    TRUNCATION_STOP_REASONS = %w[max_tokens model_context_window_exceeded].freeze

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
    # @raise [Chorus::APIError] if the API returns a non-2xx response
    # @raise [Chorus::RefusalError] if the model declined the request
    # @raise [Chorus::TruncatedResponseError] if the answer was cut off
    def chat(system_prompt:, messages:, max_tokens: DEFAULT_MAX_TOKENS)
      response = post_message(system_prompt: system_prompt, messages: messages, max_tokens: max_tokens)
      text = extract_text(response)
      check_stop_reason(response, text)
      text
    end

    private

    def post_message(system_prompt:, messages:, max_tokens:)
      uri = URI(API_URL)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.read_timeout = READ_TIMEOUT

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

    # A 200 response isn't necessarily a complete answer. Refusals and cut-off
    # answers would otherwise come back looking like normal (empty or partial)
    # text and be recorded as the agent's reply (#55). Other stop reasons
    # (end_turn, stop_sequence, ...) are treated as complete.
    def check_stop_reason(response, text)
      case (stop_reason = response["stop_reason"])
      when "refusal"
        raise RefusalError.new(stop_details: response["stop_details"], partial_text: text)
      when *TRUNCATION_STOP_REASONS
        raise TruncatedResponseError.new(stop_reason: stop_reason, partial_text: text)
      end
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
