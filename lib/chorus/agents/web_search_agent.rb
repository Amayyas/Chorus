# frozen_string_literal: true

require_relative "../agent"

module Chorus
  module Agents
    # Answers questions that need current information by searching the web,
    # with Anthropic's server-side web search tool: the search runs on
    # Anthropic's servers within the API call, with nothing to execute here.
    # See ADR 0007.
    #
    # Searches are billed per search ($10 per 1,000) on top of tokens, and
    # the results add input tokens, so a message routed here costs more than
    # one routed to :research. `max_searches` caps it per message.
    class WebSearchAgent < Chorus::Agent
      SYSTEM_PROMPT = <<~PROMPT
        You are Chorus's web search agent. You answer questions that need
        current or recent information (news, releases, prices, schedules,
        weather) by searching the web. Search before answering anything that
        may have changed since your training. Be concise, and end with the
        URLs of the sources you relied on.
      PROMPT

      # What Chorus::LLMRouter's model reads when choosing an agent.
      DESCRIPTION = "Answers questions that need current or recent information " \
                    "(news, releases, prices, weather) by searching the web."

      # The server-side web search tool (with dynamic filtering). Needs
      # Claude 4.6 or later.
      TOOL_TYPE = "web_search_20260318"

      # Searches allowed per message.
      DEFAULT_MAX_SEARCHES = 5

      # @param client [Chorus::Client] the API client used to talk to Claude
      # @param max_searches [Integer] web searches allowed per message
      def initialize(client:, max_searches: DEFAULT_MAX_SEARCHES)
        super(client: client)
        @name = :web
        @system_prompt = SYSTEM_PROMPT
        @description = DESCRIPTION
        @tools = [{ type: TOOL_TYPE, name: "web_search", max_uses: max_searches }].freeze
      end
    end
  end
end
