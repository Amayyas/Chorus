# frozen_string_literal: true

require_relative "../agent"

module Chorus
  module Agents
    # Answers questions about the conversation itself ("what did I ask you
    # earlier?", "what did the coder suggest?"). Unlike every other agent, it
    # reads a transcript of the whole conversation, capped at its last
    # `max_turns` exchanges: a deliberate exception to "slice, don't replay"
    # (ADR 0009).
    class MemoryAgent < Chorus::Agent
      SYSTEM_PROMPT = <<~PROMPT
        You are Chorus's memory agent. You answer questions about the
        conversation so far: what the user asked, what the other agents
        (coder, research, web) answered, and what was decided. You are given
        a transcript of the conversation, then the user's question. Answer
        only from the transcript; if it doesn't contain the answer, say so.
        When the user asks you to remember something, acknowledge it briefly:
        it is now part of the conversation.
      PROMPT

      # What Chorus::LLMRouter's model reads when choosing an agent.
      DESCRIPTION = "Answers questions about this conversation itself: what was asked, " \
                    "answered or decided earlier, and notes the user asks to remember."

      # Exchanges the transcript shows in full; older ones are only counted.
      DEFAULT_MAX_TURNS = 30

      # @return [Integer] exchanges shown in full in the transcript
      attr_reader :max_turns

      # @param client [Chorus::Client] the API client used to talk to Claude
      # @param max_turns [Integer] exchanges shown in full (1 or more)
      # @raise [ArgumentError] if max_turns is not a positive Integer
      def initialize(client:, max_turns: DEFAULT_MAX_TURNS)
        super(client: client)
        unless max_turns.is_a?(Integer) && max_turns.positive?
          raise ArgumentError, "max_turns must be an Integer >= 1, got #{max_turns.inspect}"
        end

        @name = :memory
        @system_prompt = SYSTEM_PROMPT
        @description = DESCRIPTION
        @max_turns = max_turns
      end

      # A transcript of the conversation instead of the usual slice.
      #
      # @param context [Chorus::Context]
      # @param task [String] the user's question
      # @return [Array<Hash>]
      def slice_from(context, task)
        context.transcript_for(task, max_turns: max_turns)
      end
    end
  end
end
