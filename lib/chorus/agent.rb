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

    # What this agent is shown for `task`: by default its slice of the
    # conversation (Context#slice_for). An agent that needs a different view
    # overrides this, as Chorus::Agents::MemoryAgent does (ADR 0009).
    #
    # @param context [Chorus::Context]
    # @param task [String] the current user message
    # @return [Array<Hash>] messages shaped as `{role:, content:}`
    def slice_from(context, task)
      context.slice_for(name, task)
    end

    # Sends a context slice to the LLM and returns its text response.
    #
    # @param context_slice [Array<Hash>] messages formatted as `{role:, content:}`,
    #   as produced by `Chorus::Context#slice_for`.
    # @param extra_tools [Array<Hash>] client tools offered for this call only,
    #   on top of the agent's own `tools` (e.g. `ask_agent`, ADR 0012)
    # @param tool_handler [#call, nil] runs those client tools; see
    #   Chorus::Client#chat
    # @param on_text [#call, nil] receives the answer's text as it's written
    #   (ADR 0018); see Chorus::Client#chat
    # @param on_search [#call, nil] receives each web search's query
    #   (ADR 0020); see Chorus::Client#chat
    # @param on_source [#call, nil] receives each cited source's `url` and
    #   `title` (ADR 0023); see Chorus::Client#chat
    # @return [String] the agent's response text
    def call(context_slice, extra_tools: [], tool_handler: nil, on_text: nil, on_search: nil, # rubocop:disable Metrics/ParameterLists
             on_source: nil)
      options = {}
      all_tools = [*tools, *extra_tools]
      options[:tools] = all_tools unless all_tools.empty?
      options[:tool_handler] = tool_handler if tool_handler
      options[:on_text] = on_text if on_text
      options[:on_search] = on_search if on_search
      options[:on_source] = on_source if on_source
      @client.chat(system_prompt: system_prompt, messages: context_slice, agent: name, **options)
    end
  end
end
