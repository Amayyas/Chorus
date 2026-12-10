# frozen_string_literal: true

module Chorus
  class Client
    # @api private
    #
    # The latest usage one streamed response has reported, from the API's
    # own `message_start` and `message_delta` events (ADR 0021), so a
    # response that fails partway through can still be counted. Never reads
    # the SDK's private snapshot of the message.
    class StreamUsage
      # What the events report. A `message_delta` reports the running
      # totals: each field it gives replaces the one before.
      FIELDS = %i[input_tokens output_tokens cache_creation_input_tokens cache_read_input_tokens
                  server_tool_use iterations].freeze

      # The usage of a response cut short, with the `model` and `usage`
      # Chorus::Usage::Call.from reads from a whole message.
      Response = Struct.new(:model, :usage)
      Counts = Struct.new(*FIELDS)
      private_constant :Counts

      # @param event [Object] an event yielded by the SDK's stream
      # @return [void]
      def add(event)
        case event.type
        when :message_start then start(event.message)
        when :message_delta then update(event.usage) if @response
        end
      end

      # @return [Response, nil] the usage reported so far, or nil before
      #   `message_start`, when nothing has been billed
      attr_reader :response

      private

      def start(message)
        usage = message.usage
        @response = Response.new(message.model, Counts.new(*FIELDS.map { |field| usage.public_send(field) }))
      end

      def update(usage)
        FIELDS.each do |field|
          value = usage.public_send(field)
          @response.usage[field] = value unless value.nil?
        end
      end
    end
  end
end
