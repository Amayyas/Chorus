# frozen_string_literal: true

module Chorus
  # Formats a conversation as readable text, one line per message, each
  # prefixed with its speaker ("User", or the agent's name). Used by the
  # memory agent's transcript (ADR 0009) and by the layered summary's input
  # (ADR 0014).
  module Transcript
    # @param messages [Array<Chorus::Context::Message>] oldest first
    # @return [Array<Array<Chorus::Context::Message>>] the messages grouped
    #   into exchanges: each user message with whatever was recorded after it
    def self.exchanges(messages)
      messages.slice_before { |message| message.role == :user }.to_a
    end

    # @param exchanges [Array<Array<Chorus::Context::Message>>]
    # @param max_turns [Integer] exchanges shown in full; older ones are
    #   counted on a first line
    # @return [Array<String>]
    def self.lines(exchanges, max_turns)
      return ["(nothing has been said yet)"] if exchanges.empty?

      recent = exchanges.last(max_turns)
      omitted = exchanges.size - recent.size
      lines = recent.flatten.map { |message| "#{speaker(message)}: #{message.content}" }
      lines.unshift("(#{omitted} earlier exchange#{'s' unless omitted == 1} omitted)") if omitted.positive?
      lines
    end

    def self.speaker(message)
      return "User" if message.role == :user

      message.agent ? message.agent.to_s : "Assistant"
    end
  end
end
