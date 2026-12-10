# frozen_string_literal: true

module Chorus
  class Client
    # @api private
    #
    # Passes what a streamed response says as it's written to the callbacks
    # given to Chorus::Client#chat: each fragment of text to `on_text`
    # (ADR 0018), and each web search's query to `on_search` (ADR 0020).
    module StreamListener
      # @param on_text [#call, nil]
      # @param on_search [#call, nil]
      # @return [Proc, nil] called with each event of the stream; nil when
      #   neither callback is given, so the stream needn't be read event by
      #   event
      def self.for(on_text:, on_search:)
        return unless on_text || on_search

        lambda do |event|
          case event.type
          when :text then on_text&.call(event.text)
          when :content_block_stop then search(event.content_block, on_search)
          end
        end
      end

      # A web_search call's input is complete, decoded, when its block
      # ends: that's when the server runs it. Input that couldn't be decoded
      # stays a String, and is skipped.
      def self.search(block, on_search)
        return unless on_search && block.type == :server_tool_use && block.name == :web_search

        query = block.input[:query] if block.input.is_a?(Hash)
        on_search.call(query) if query.is_a?(String)
      end
      private_class_method :search
    end
  end
end
