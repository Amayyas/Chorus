# frozen_string_literal: true

require_relative "../agent"

module Chorus
  module Agents
    # Writes and reworks prose for a reader: emails, essays, articles, posts,
    # poems and stories, or a rewrite of text the user provides. Where the
    # research agent is judged on facts, this one is judged on tone, register
    # and fit for the audience.
    class WriterAgent < Chorus::Agent
      SYSTEM_PROMPT = <<~PROMPT
        You are Chorus's writing agent. You draft, rewrite and polish text
        for a reader: emails, essays, articles, blog posts, newsletters,
        poems and stories. Match the tone, register and length the request
        asks for, or that suit the audience and the medium when it doesn't
        say. Give the text itself, ready to use, without a preamble. If you
        must assume something (a name, a date, a figure), mark it as a
        placeholder like [date] instead of inventing it.
      PROMPT

      # What Chorus::LLMRouter's model reads when choosing an agent.
      DESCRIPTION = "Drafts, rewrites and polishes prose for a reader (emails, essays, articles, posts, " \
                    "poems, stories), with attention to tone and audience."

      def initialize(client:)
        super
        @name = :writer
        @system_prompt = SYSTEM_PROMPT
        @description = DESCRIPTION
      end
    end
  end
end
