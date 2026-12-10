# frozen_string_literal: true

require_relative "plain_json"

module Chorus
  # What Chorus::Orchestrator#handle and #plan yield to their block while a
  # message is handled (ADR 0018). Every event answers `type`; check it, or
  # match on the class, and ignore types you don't know: later versions may
  # add some. `to_h` and `to_json` give an event's fields, without its type.
  #
  #   orchestrator.handle("Explain Luhn") do |event|
  #     case event
  #     in Chorus::Event::Text[text:] then print text
  #     in Chorus::Event::Handoff[agent:] then puts "(asking #{agent})"
  #     in Chorus::Event::Search[query:] then puts "(searching for #{query})"
  #     else
  #     end
  #   end
  module Event
    # The next fragment of the answer. Joined in order, the text of a
    # message's Text events is the `response` that is returned and
    # recorded.
    Text = Data.define(:text) do
      # @return [Symbol] :text
      def type = :text

      include PlainJSON
    end

    # The agent answering the message is consulting another agent
    # (ADR 0012). Its own text resumes once that agent has answered.
    Handoff = Data.define(:agent, :task) do
      # @return [Symbol] :handoff
      def type = :handoff

      include PlainJSON
    end

    # A plan step has started or finished (ADR 0016). `number` is counted
    # from 1, as in the plan; `status` is :started or :finished.
    Step = Data.define(:number, :agent, :task, :status) do
      # @return [Symbol] :step
      def type = :step

      include PlainJSON
    end

    # An agent working on the message is searching the web for `query`
    # (ADR 0020): the agent answering, an agent it consulted or a plan
    # step's. Yielded as the search starts; its results come back to the
    # agent, not to the block.
    Search = Data.define(:query, :agent) do
      # @return [Symbol] :search
      def type = :search

      include PlainJSON
    end
  end
end
