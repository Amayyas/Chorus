# frozen_string_literal: true

require "anthropic"
require_relative "../errors"
require_relative "error_translation"
require_relative "stream_usage"

module Chorus
  class Client
    # @api private
    #
    # Sends one request as a stream (ADR 0018) and returns the whole
    # message, as `create` would. The SDK retries only until the stream
    # opens; an error partway through is raised. A stream that ends before
    # the message does (no stop reason) is a dropped connection, not a
    # short answer. The stream is closed however it ends, so an exception
    # from `on_text` or `on_search` doesn't leave the connection open.
    module StreamedRequest
      # @param anthropic [Anthropic::Client]
      # @param params [Hash] the request's parameters, as the SDK takes them
      # @param listener [#call, nil] given each event (StreamListener)
      # @param cut_short [Array] where a response that fails once the API
      #   has started it, however it fails, adds what it used so far
      #   (a StreamUsage::Response, ADR 0021)
      # @return [BetaMessage]
      # @raise [Chorus::APIError] translated from the SDK's
      def self.call(anthropic, params, listener, cut_short)
        usage = StreamUsage.new
        stream = anthropic.beta.messages.stream(**params)
        message = read(stream, listener, usage)
        usage = nil
        message
      rescue Anthropic::Errors::APIError => e
        raise ErrorTranslation.call(e)
      ensure
        stream&.close
        cut_short << usage.response if usage&.response
      end

      # Every stream is read event by event, to count what it uses.
      def self.read(stream, listener, usage)
        stream.each do |event|
          usage.add(event)
          listener&.call(event)
        end
        finished(stream.accumulated_message, stream.status)
      end

      def self.finished(message, status)
        return message if message&.stop_reason

        raise ConnectionError.new("The stream ended before the message was complete", status: status)
      end

      private_class_method :read, :finished
    end
  end
end
