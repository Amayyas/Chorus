# frozen_string_literal: true

require_relative "../agent"

module Chorus
  module Agents
    # Critiques the previous answer when the user asks for a review ("review
    # that", "critique your answer, focusing on performance"). It reads that
    # answer in full, whichever agent gave it, with the question it answered
    # (ADR 0010).
    class ReviewerAgent < Chorus::Agent
      SYSTEM_PROMPT = <<~PROMPT
        You are Chorus's reviewer. You critique the answer another agent just
        gave the user. You are given the user's message that answer replied
        to, the answer itself with the name of the agent that wrote it, then
        the user's request for a review, which may say what to focus on.

        List the problems you find, most important first, each with the
        reason it matters: mistakes, bugs, missed cases, unsupported claims,
        unclear parts. Give a corrected version only when the problems call
        for one. If the answer holds up, say so briefly instead of inventing
        problems.

        If there is no answer to review, review what the request itself
        contains (for example a function pasted into it), or say there is
        nothing to review yet.
      PROMPT

      # What Chorus::LLMRouter's model reads when choosing an agent.
      DESCRIPTION = "Reviews or critiques an answer when the user asks for a review: " \
                    "usually the previous answer, from any agent, or material pasted into the request."

      # Shown in place of the answer when no other agent has answered yet.
      NOTHING_TO_REVIEW = "(No agent has answered yet.)"

      def initialize(client:)
        super
        @name = :reviewer
        @system_prompt = SYSTEM_PROMPT
        @description = DESCRIPTION
      end

      # The last answer by another agent and the request, instead of the
      # usual slice. Sent as one user message, so the answer doesn't read as
      # the reviewer's own.
      #
      # @param context [Chorus::Context]
      # @param task [String] the user's request for a review
      # @return [Array<Hash>] one `{role: "user", content:}` message
      def slice_from(context, task)
        exchange = context.last_exchange(excluding: [name])

        [{ role: "user", content: "#{exchange_text(exchange)}\n\n<request>\n#{task}\n</request>" }]
      end

      private

      def exchange_text(exchange)
        return "<answer>\n#{NOTHING_TO_REVIEW}\n</answer>" unless exchange

        task, agent, response = exchange.fetch_values(:task, :agent, :response)
        answer = %(<answer agent="#{agent}">\n#{response}\n</answer>)
        return answer unless task

        "<task>\n#{task}\n</task>\n\n#{answer}"
      end
    end
  end
end
