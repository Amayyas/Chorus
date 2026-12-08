# frozen_string_literal: true

require "anthropic"
require_relative "errors"
require_relative "usage"
require_relative "client/completion"

module Chorus
  # Thin wrapper around Anthropic's official Ruby SDK (see ADR 0004). This is
  # the ONLY class in Chorus allowed to talk to the API — every agent goes
  # through it.
  #
  # It keeps Chorus's own interface on top of the SDK: `chat` returns the
  # answer as a String, a response that isn't a complete answer raises a
  # Chorus::ResponseError, and SDK exceptions are translated into
  # Chorus::APIError and its subclasses. Retries, backoff, timeouts and the
  # API version come from the SDK.
  class Client
    DEFAULT_MODEL = "claude-opus-5-5"

    # Claude Opus 5.5 always thinks before answering, and thinking counts
    # toward max_tokens, so this leaves room for both. Much higher than this
    # needs streaming (the SDK refuses non-streaming calls it expects to
    # exceed 10 minutes).
    DEFAULT_MAX_TOKENS = 16_000

    # How much the model thinks (output_config.effort). Sent explicitly so a
    # change in the API's own default can't silently change Chorus.
    DEFAULT_EFFORT = "medium"
    EFFORT_LEVELS = %w[low medium high xhigh max].freeze

    # Beta that enables `fallbacks: :default`: when a safety classifier
    # declines a request, the API re-runs it on a recommended model chosen
    # by refusal category (e.g. cyber -> Claude Opus 4.8), in the same call.
    # A RefusalError then means every model in the chain refused.
    FALLBACK_BETA = "server-side-fallback-2026-07-01"

    # Retries after a failed retryable request (408/409/429/5xx, connection
    # errors), with exponential backoff and jitter, honouring `retry-after`.
    DEFAULT_MAX_RETRIES = Anthropic::Client::DEFAULT_MAX_RETRIES

    # Seconds to wait for each attempt. With retries, one `chat` can take up to
    # (max_retries + 1) times this before failing.
    DEFAULT_TIMEOUT = Anthropic::Client::DEFAULT_TIMEOUT_IN_SECONDS

    # How many times `chat` re-sends a turn that a server-side tool paused
    # (stop_reason "pause_turn") before giving up. See ADR 0007.
    MAX_RESUMES = 5

    # How many rounds of client tool results `chat` sends back in one call
    # before giving up, as a safety net against a model that keeps calling
    # tools (ADR 0012).
    MAX_TOOL_ROUNDS = 10

    # Stop reasons that mean the answer was cut off rather than finished.
    # "pause_turn" only counts once MAX_RESUMES resumes have been used up.
    TRUNCATION_STOP_REASONS = %i[max_tokens model_context_window_exceeded pause_turn].freeze

    # SDK exception => Chorus error class, checked in order (first match wins).
    # Anything else becomes a plain Chorus::APIError.
    ERROR_CLASSES = {
      Anthropic::Errors::APIConnectionError => ConnectionError,
      Anthropic::Errors::AuthenticationError => AuthenticationError,
      Anthropic::Errors::PermissionDeniedError => AuthenticationError,
      Anthropic::Errors::RateLimitError => RateLimitError,
      Anthropic::Errors::OverloadedError => OverloadedError
    }.freeze

    # Every argument defaults to the matching `Chorus.configuration` setting
    # (see Chorus.configure), read when the client is created.
    #
    # @param api_key [String, nil] Anthropic API key. When nil, the SDK finds
    #   credentials itself: ANTHROPIC_API_KEY, ANTHROPIC_AUTH_TOKEN, or an
    #   `ant auth login` profile.
    # @param model [String] model id to use for every call made by this client.
    # @param effort [String, nil] how much the model thinks: one of
    #   EFFORT_LEVELS, or nil to leave it out of the request (for models that
    #   don't accept it, such as Claude Haiku 4.5).
    # @param fallbacks [Boolean] whether a declined request may be re-run on
    #   another model (see FALLBACK_BETA). The answer can then come from that
    #   model, billed at its rates. Set false to always get the configured
    #   model, or for a model with no server-side fallback.
    # @param max_retries [Integer] retries after a retryable failure; 0 to
    #   fail on the first error.
    # @param timeout [Numeric] seconds to wait for each attempt.
    # @param on_usage [#call, nil] receives each Chorus::Usage::Call as a
    #   `chat` call ends, even one that then raises (ADR 0015)
    # @raise [Chorus::MissingAPIKeyError] if no credentials can be found
    # @raise [ArgumentError] if effort is not nil or one of EFFORT_LEVELS
    #
    # All optional keywords with defaults, mirroring the SDK client's own
    # options; grouping them into a config object would only add ceremony.
    # rubocop:disable-next Metrics/ParameterLists
    def initialize(api_key: Chorus.configuration.api_key, model: Chorus.configuration.model,
                   effort: Chorus.configuration.effort, fallbacks: Chorus.configuration.fallbacks,
                   max_retries: Chorus.configuration.max_retries, timeout: Chorus.configuration.timeout,
                   on_usage: Chorus.configuration.on_usage)
      validate_effort(effort)
      raise MissingAPIKeyError unless credentials_available?(api_key)

      @model = model
      @effort = effort
      @fallbacks = fallbacks
      @on_usage = on_usage
      @anthropic = Anthropic::Client.new(api_key: api_key, max_retries: max_retries, timeout: timeout)
    end

    # Sends a single-turn (or multi-turn) request to the Messages API.
    #
    # @param system_prompt [String] the system prompt describing the agent's role.
    # @param messages [Array<Hash>] conversation turns, each `{role:, content:}`.
    # @param max_tokens [Integer] maximum tokens to generate.
    # @param output_schema [Hash, nil] a JSON schema the answer must follow
    #   (structured outputs, `output_config.format`). The answer is then a
    #   JSON document as a String, guaranteed to parse and match the schema.
    # @param tools [Array<Hash>, nil] tool definitions, sent as is, e.g. the
    #   server-side `{type: "web_search_20260318", name: "web_search"}`. A
    #   turn the server pauses mid-tool is resumed automatically.
    # @param tool_handler [#call, nil] runs the client tools among `tools`.
    #   Called with each tool call's name and input (a Hash), it returns the
    #   result as a String, or raises Chorus::ToolError to send back an error
    #   result instead. The turn then continues, at most MAX_TOOL_ROUNDS
    #   times. Without a handler, a client tool call ends the answer.
    # @param purpose [Symbol] what the call is for, as its usage reports it
    #   (ADR 0015): :agent, :plan, :router, :summary or :merge
    # @param agent [Symbol, nil] the agent making the call, if any
    # @return [String] the text of Claude's response, across every round.
    #   What it used goes to the open Chorus::Usage scope and to `on_usage`,
    #   whether or not it raises.
    # @raise [Chorus::APIError] if the call fails (after the SDK's retries)
    # @raise [Chorus::RefusalError] if the model declined the request
    # @raise [Chorus::TruncatedResponseError] if the answer was cut off, or
    #   still calling tools after MAX_TOOL_ROUNDS rounds
    #
    # All optional keywords past the first two; see #initialize.
    def chat(system_prompt:, messages:, max_tokens: DEFAULT_MAX_TOKENS, output_schema: nil, tools: nil, # rubocop:disable Metrics/ParameterLists
             tool_handler: nil, purpose: :agent, agent: nil)
      params = request_params(system_prompt, messages, max_tokens, output_schema)
      params[:tools] = tools if tools
      completion = Completion.new(params, tool_handler: tool_handler, create_message: method(:create_message))
      begin
        message, text = completion.run
        check_stop_reason(message, text)
        text
      ensure
        report_usage(completion.responses, purpose, agent)
      end
    end

    private

    def report_usage(responses, purpose, agent)
      Usage::Call.from(responses, purpose: purpose, agent: agent).each do |call|
        Usage.record(call)
        @on_usage&.call(call)
      end
    end

    def create_message(params)
      @anthropic.beta.messages.create(**params)
    rescue Anthropic::Errors::APIError => e
      raise translate_error(e)
    end

    def request_params(system_prompt, messages, max_tokens, output_schema)
      params = { model: @model, max_tokens: max_tokens, system_: system_prompt, messages: messages }
      output_config = output_config_for(output_schema)
      params[:output_config] = output_config unless output_config.empty?
      if @fallbacks
        params[:fallbacks] = :default
        params[:betas] = [FALLBACK_BETA]
      end
      params
    end

    # `format_` is the SDK's name for the API's `output_config.format`.
    def output_config_for(output_schema)
      config = {}
      config[:effort] = @effort if @effort
      config[:format_] = { type: :json_schema, schema: output_schema } if output_schema
      config
    end

    # A 200 response isn't necessarily a complete answer. Refusals and cut-off
    # answers would otherwise come back looking like normal (empty or partial)
    # text and be recorded as the agent's reply (#55). Other stop reasons
    # (end_turn, stop_sequence, ...) are treated as complete.
    def check_stop_reason(message, text)
      case (stop_reason = message.stop_reason)
      when :refusal
        details = message.stop_details
        raise RefusalError.new(partial_text: text, category: details&.category&.to_s,
                               explanation: details&.explanation)
      when *TRUNCATION_STOP_REASONS
        raise TruncatedResponseError.new(stop_reason: stop_reason.to_s, partial_text: text)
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
    # blocks (thinking, fallback markers, tool use/results) are skipped.

    # Maps an SDK exception onto Chorus's error classes, so callers only ever
    # rescue Chorus::APIError (the SDK exception stays reachable as `#cause`).
    def translate_error(error)
      error_class = ERROR_CLASSES.find { |sdk_class, _| error.is_a?(sdk_class) }&.last || APIError
      error_type = error.respond_to?(:type) ? error.type&.to_s : nil
      error_class.new("Anthropic API error (#{error.status || 'no response'}): #{error.message}",
                      status: error.status, error_type: error_type)
    end

    def validate_effort(effort)
      return if effort.nil? || EFFORT_LEVELS.include?(effort)

      raise ArgumentError, "effort must be one of #{EFFORT_LEVELS.join(', ')} or nil, got #{effort.inspect}"
    end

    # An explicit key wins; otherwise ask the SDK's own credential lookup
    # (ANTHROPIC_API_KEY, ANTHROPIC_AUTH_TOKEN, `ant auth login` profiles,
    # workload identity), which only reads the environment and config files.
    # Without this check a missing key would surface as a 401 on first use.
    def credentials_available?(api_key)
      return !api_key.empty? unless api_key.nil?

      !ENV["ANTHROPIC_API_KEY"].to_s.empty? || !Anthropic::Credentials.default_credentials.nil?
    end
  end
end
