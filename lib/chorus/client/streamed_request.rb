# frozen_string_literal: true

require "anthropic"
require_relative "../errors"
require_relative "error_translation"
require_relative "stream_usage"

module Chorus
  class Client
    # @api private
    #
    # Sends each request of one `Client#chat` call as a stream (ADR 0018) and
    # returns the whole message, as `create` would. The SDK retries only
    # until the stream opens. A stream that ends before the message does (no
    # stop reason) is a dropped connection, not a short answer. The stream is
    # closed however it ends, so an exception from `on_text` or `on_search`
    # doesn't leave the connection open.
    #
    # A stream that fails once open is sent again (ADR 0022), up to
    # `max_retries` times, waiting as the SDK does, as long as it passed
    # nothing to the callbacks and the failure is one the SDK would retry:
    # an overload, a rate limit, a server error, or a dropped connection.
    #
    # One per `chat` call; not shared across threads.
    class StreamedRequest
      # The error events retried partway through a stream (ADR 0022). A
      # dropped connection, a Chorus::ConnectionError, is retried too.
      RETRIED_ERROR_TYPES = %w[overloaded_error rate_limit_error api_error].freeze

      # @param anthropic [Anthropic::Client]
      # @param listener [#call, nil] given each event (StreamListener); it
      #   returns whether it passed something on to the caller
      # @param max_retries [Integer] retries of a request whose stream
      #   failed once open
      def initialize(anthropic, listener:, max_retries:)
        @anthropic = anthropic
        @listener = listener
        @max_retries = max_retries
        @cut_short = []
      end

      # @return [Array<StreamUsage::Response>] the usage of each response
      #   that failed once the API had started it, however it failed
      #   (ADR 0021), retried or not
      attr_reader :cut_short

      # @param params [Hash] the request's parameters, as the SDK takes them
      # @return [BetaMessage]
      # @raise [Chorus::APIError] translated from the SDK's, once the
      #   retries are used up
      def call(params)
        retries = 0
        begin
          attempt(params)
        rescue APIError => e
          raise unless retry?(e, retries)

          Kernel.sleep(self.class.delay(retries))
          retries += 1
          retry
        end
      end

      # As the SDK waits between its own retries: 0.5 s doubling up to 8 s,
      # minus up to 25% jitter.
      #
      # @param retries [Integer] retries made so far
      # @return [Float] seconds
      def self.delay(retries)
        backoff = Anthropic::Client::DEFAULT_INITIAL_RETRY_DELAY * (2**retries)
        [backoff, Anthropic::Client::DEFAULT_MAX_RETRY_DELAY].min * (1 - (0.25 * Kernel.rand))
      end

      private

      # `@retryable` holds while this attempt's stream is open and has passed
      # nothing to the caller.
      def attempt(params)
        @retryable = false
        usage = StreamUsage.new
        stream = @anthropic.beta.messages.stream(**params)
        @retryable = true
        message = read(stream, usage)
        usage = nil
        message
      rescue Anthropic::Errors::APIError => e
        raise ErrorTranslation.call(e)
      ensure
        stream&.close
        @cut_short << usage.response if usage&.response
      end

      # Every stream is read event by event, to count what it uses.
      def read(stream, usage)
        stream.each do |event|
          usage.add(event)
          pass(event) if @listener
        end
        finished(stream.accumulated_message, stream.status)
      end

      # Until the listener returns, it may have passed something on: an
      # error it raises, even a Chorus::APIError, is the caller's own.
      def pass(event)
        retryable = @retryable
        @retryable = false
        passed = @listener.call(event)
        @retryable = retryable && !passed
      end

      def finished(message, status)
        return message if message&.stop_reason

        raise ConnectionError.new("The stream ended before the message was complete", status: status)
      end

      def retry?(error, retries)
        @retryable && retries < @max_retries &&
          (error.is_a?(ConnectionError) || RETRIED_ERROR_TYPES.include?(error.error_type))
      end
    end
  end
end
