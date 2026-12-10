# frozen_string_literal: true

module Chorus
  # Raised when no Anthropic credentials can be found: no `api_key:` was
  # given, ANTHROPIC_API_KEY and ANTHROPIC_AUTH_TOKEN are unset, and there is
  # no `ant auth login` profile.
  class MissingAPIKeyError < StandardError
    def initialize(msg = "No Anthropic credentials found. Export ANTHROPIC_API_KEY " \
                         "(or run `ant auth login`) before using Chorus.")
      super
    end
  end

  # Raised when a call to the Anthropic API fails: an HTTP error status, an
  # error partway through a stream, or no response at all. Retryable failures
  # (429, 5xx, 529, dropped connections) have already been retried by the
  # time this is raised, unless they came partway through a stream that had
  # passed something on to the caller (ADR 0022). The underlying SDK
  # exception, if any, is available as `#cause`.
  class APIError < StandardError
    # @return [Integer, nil] the HTTP status, or nil if there was no response
    attr_reader :status

    # @return [String, nil] the API's error type, e.g. "invalid_request_error"
    attr_reader :error_type

    # @param message [String]
    # @param status [Integer, nil]
    # @param error_type [String, nil]
    def initialize(message = nil, status: nil, error_type: nil)
      super(message)
      @status = status
      @error_type = error_type
    end
  end

  # The API rejected the credentials (401) or they lack permission (403).
  class AuthenticationError < APIError; end

  # Still rate limited (429) after the retries.
  class RateLimitError < APIError; end

  # The API was still overloaded (529) after the retries.
  class OverloadedError < APIError; end

  # No response: the connection failed or timed out, even after the retries.
  class ConnectionError < APIError; end

  # Chorus::LLMRouter's model answered with something that isn't one of the
  # agent names. Never raised to the caller: the router falls back to keyword
  # routing and passes this to its `on_fallback` callback.
  class RoutingError < StandardError; end

  # Raised by a Chorus::Client tool handler to send an error result back to
  # the model (`is_error: true`) instead of a normal result. Never reaches
  # the caller: the model reads the message and carries on (ADR 0012).
  class ToolError < StandardError; end

  # The planner's model answered with a plan Chorus can't run: not JSON, no
  # steps, more than `max_steps`, or a step with an unknown agent or no task
  # (ADR 0011). Raised by Chorus::Orchestrator#plan before any step runs, so
  # nothing is recorded; the caller can send the message to `handle` instead.
  class PlanningError < StandardError; end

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
  # not an answer. With refusal fallbacks on, it means every model in the
  # fallback chain declined.
  class RefusalError < ResponseError
    # @return [String, nil] the refusal category from `stop_details`, e.g.
    #   "cyber"; nil when the API doesn't give one
    attr_reader :category

    # @return [String, nil] the API's explanation from `stop_details`, if any
    attr_reader :explanation

    # @param partial_text [String]
    # @param category [String, nil] informational, and possibly absent
    # @param explanation [String, nil] informational, and possibly absent
    def initialize(partial_text:, category: nil, explanation: nil)
      @category = category
      @explanation = explanation
      super("The model declined the request#{" (#{category})" if category}",
            stop_reason: "refusal", partial_text: partial_text)
    end
  end

  # Raised when the answer was cut off before it finished: it hit `max_tokens`,
  # ran out of context window, or a server-side tool was still paused after
  # Client::MAX_RESUMES resumes.
  class TruncatedResponseError < ResponseError
    # @param stop_reason [String] "max_tokens", "model_context_window_exceeded"
    #   or "pause_turn"
    # @param partial_text [String]
    def initialize(stop_reason:, partial_text:)
      super("The response was cut off before it finished (#{stop_reason})",
            stop_reason: stop_reason, partial_text: partial_text)
    end
  end
end
