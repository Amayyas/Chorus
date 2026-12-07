# frozen_string_literal: true

require "time"

module Chorus
  module Stores
    # How a Chorus::Context::Message is handed to a store and read back
    # (ADR 0008): a Hash of JSON-friendly values, so any store can write it
    # as is.
    module MessageFormat
      module_function

      # @param message [Chorus::Context::Message]
      # @return [Hash] `role`, `content`, `agent` (Strings or nil) and an
      #   ISO 8601 `timestamp`
      def dump(message)
        { role: message.role.to_s, content: message.content, agent: message.agent&.to_s,
          timestamp: message.timestamp.utc.iso8601(6) }
      end

      # @param saved [Hash] as returned by a store's `load`; string or
      #   symbol keys
      # @return [Chorus::Context::Message]
      def load(saved)
        saved = saved.transform_keys(&:to_s)
        Context::Message.new(role: saved["role"].to_sym, content: saved["content"],
                             agent: saved["agent"]&.to_sym, timestamp: Time.iso8601(saved["timestamp"]))
      end
    end
  end
end
