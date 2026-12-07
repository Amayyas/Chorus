# frozen_string_literal: true

module Chorus
  # Base class for every Chorus agent. A concrete agent only needs to define
  # its `name` and `system_prompt` (and a `description` if it should be
  # reachable through Chorus::LLMRouter) — the call to the LLM is factored
  # out here.
  class Agent
    # @return [Symbol] the agent's identifier, e.g. :coder
    attr_reader :name

    # @return [String] the system prompt describing this agent's role and limits
    attr_reader :system_prompt

    # @return [String, nil] one line saying what this agent handles, shown to
    #   Chorus::LLMRouter's model when it picks an agent
    attr_reader :description

    # @return [Array<Hash>, nil] tool definitions sent with every call (e.g.
    #   server-side web search), or nil for an agent that uses no tools
    attr_reader :tools

    # @param client [Chorus::Client] the API client used to talk to Claude
    def initialize(client:)
      @client = client
    end

    # Sends a context slice to the LLM and returns its text response.
    #
    # @param context_slice [Array<Hash>] messages formatted as `{role:, content:}`,
    #   as produced by `Chorus::Context#slice_for`.
    # @return [String] the agent's response text
    def call(context_slice)
      return @client.chat(system_prompt: system_prompt, messages: context_slice) unless tools

      @client.chat(system_prompt: system_prompt, messages: context_slice, tools: tools)
    end
  end
end
