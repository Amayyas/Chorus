# frozen_string_literal: true

require "anthropic"
require_relative "../errors"

module Chorus
  class Client
    # Maps an SDK exception onto Chorus's error classes, so callers only
    # ever rescue Chorus::APIError (the SDK exception stays reachable as
    # `#cause`).
    module ErrorTranslation
      # SDK exception => Chorus error class, checked in order (first match
      # wins).
      ERROR_CLASSES = {
        Anthropic::Errors::APIConnectionError => ConnectionError,
        Anthropic::Errors::AuthenticationError => AuthenticationError,
        Anthropic::Errors::PermissionDeniedError => AuthenticationError,
        Anthropic::Errors::RateLimitError => RateLimitError,
        Anthropic::Errors::OverloadedError => OverloadedError
      }.freeze

      # Error type => Chorus error class, for an error the SDK couldn't
      # class by its HTTP status: one sent partway through a stream comes
      # with the stream's status, 200 (ADR 0018). Anything else becomes a
      # plain Chorus::APIError.
      ERROR_TYPES = {
        "overloaded_error" => OverloadedError,
        "rate_limit_error" => RateLimitError
      }.freeze

      # @param error [Anthropic::Errors::APIError]
      # @return [Chorus::APIError]
      def self.call(error)
        error_type = error.type&.to_s if error.respond_to?(:type)
        error_class = ERROR_CLASSES.find { |sdk_class, _| error.is_a?(sdk_class) }&.last
        error_class ||= ERROR_TYPES.fetch(error_type, APIError)
        error_class.new("Anthropic API error (#{error.status || 'no response'}): #{error.message}",
                        status: error.status, error_type: error_type)
      end
    end
  end
end
