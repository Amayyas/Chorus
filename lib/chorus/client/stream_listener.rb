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
      # @return [Proc, nil] called with each event of the stream, it returns
      #   true once it has passed something to a callback, and nil otherwise
      #   (ADR 0022); nil when neither callback is given
      def self.for(on_text:, on_search:)
        return unless on_text || on_search

        lambda do |event|
          case event.type
          when :text then text(event.text, on_text)
          when :content_block_stop then search(event.content_block, on_search)
          end
        end
      end

      def self.text(text, on_text)
        return unless on_text

        on_text.call(text)
        true
      end

      # A web_search call's input is complete, decoded, when its block
      # ends: that's when the server runs it. Input that couldn't be decoded
      # stays a String, and is skipped.
      def self.search(block, on_search)
        return unless on_search && block.type == :server_tool_use && block.name == :web_search

        query = block.input[:query] if block.input.is_a?(Hash)
        return unless query.is_a?(String)

        on_search.call(query)
        true
      end
      private_class_method :text, :search
    end
  end
end
