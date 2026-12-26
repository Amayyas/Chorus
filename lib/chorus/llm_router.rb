# frozen_string_literal: true

require "json"
require_relative "client"
require_relative "errors"
require_relative "router"
require_relative "agents/coder_agent"
require_relative "agents/research_agent"
require_relative "agents/web_search_agent"
require_relative "agents/memory_agent"
require_relative "agents/reviewer_agent"
require_relative "agents/writer_agent"

module Chorus
  # Routes each message by asking a small, fast model which agent should
  # handle it (ADR 0006). Opt-in: the keyword Chorus::Router stays the
  # default. Turn this one on with `Chorus.configure { |c| c.router = :llm }`
  # or `Orchestrator.new(router: Chorus::LLMRouter.new)`.
  #
  # Each message costs one extra, small API call. Structured outputs
  # constrain the answer to one of the agent names. If the call fails for
  # any reason, the message is routed by keyword instead: routing never
  # stops a message from being answered.
  #
  # Safe to share across threads: it holds no per-message state.
  class LLMRouter
    DEFAULT_MODEL = "claude-haiku-5-5"
    DEFAULT_EFFORT = "low"

    # Fall back to keyword routing quickly rather than hold up the message
    # while the API struggles.
    DEFAULT_MAX_RETRIES = 1
    DEFAULT_TIMEOUT = 30

    # The answer itself is a handful of tokens; the rest leaves room for the
    # model's (adaptive) thinking at low effort.
    MAX_TOKENS = 1024

    # The built-in agents and their descriptions.
    DEFAULT_AGENTS = {
      coder: Agents::CoderAgent::DESCRIPTION,
      research: Agents::ResearchAgent::DESCRIPTION,
      web: Agents::WebSearchAgent::DESCRIPTION,
      memory: Agents::MemoryAgent::DESCRIPTION,
      reviewer: Agents::ReviewerAgent::DESCRIPTION,
      writer: Agents::WriterAgent::DESCRIPTION
    }.freeze

    # @return [Hash{Symbol => String}] the agents it chooses between, with
    #   the description its model reads for each
    attr_reader :agents

    # @param agents [Hash{Symbol => String}] agent name => one-line
    #   description of what that agent handles
    # @param client [Chorus::Client, nil] the client for routing calls. By
    #   default, one for DEFAULT_MODEL at DEFAULT_EFFORT, with refusal
    #   fallbacks off (Claude Haiku 5.5 has none), DEFAULT_MAX_RETRIES and
    #   DEFAULT_TIMEOUT; credentials come from Chorus.configuration.
    # @param fallback [#route, nil] used when the routing call fails.
    #   Defaults to a keyword router over the same agents.
    # @param on_fallback [#call, nil] receives the error each time `fallback`
    #   is used (Chorus::APIError, Chorus::ResponseError or
    #   Chorus::RoutingError), e.g. for logging
    # @raise [ArgumentError] if `agents` is empty or a description is missing
    def initialize(agents: DEFAULT_AGENTS, client: nil, fallback: nil, on_fallback: nil)
      @agents = validate_agents(agents)
      @client = client || default_client
      @fallback = fallback || Router.new(agents: @agents)
      @on_fallback = on_fallback
      @system_prompt = build_system_prompt
      @output_schema = build_output_schema
    end

    # @param message [String] the raw user message
    # @param previous_agent [Symbol, nil] the agent that answered the last
    #   turn, so a follow-up with no topic of its own can stay with it
    # @return [Symbol] the name of the agent that should handle `message`
    def route(message, previous_agent: nil)
      answer = @client.chat(
        system_prompt: @system_prompt,
        messages: [{ role: "user", content: user_turn(message, previous_agent) }],
        max_tokens: MAX_TOKENS,
        output_schema: @output_schema,
        purpose: :router
      )
      agent_named_in(answer)
    rescue APIError, ResponseError, RoutingError => e
      @on_fallback&.call(e)
      @fallback.route(message, previous_agent: previous_agent)
    end

    private

    def default_client
      Client.new(model: DEFAULT_MODEL, effort: DEFAULT_EFFORT, fallbacks: false,
                 max_retries: DEFAULT_MAX_RETRIES, timeout: DEFAULT_TIMEOUT)
    end

    def build_system_prompt
      roster = @agents.map { |name, description| "- #{name}: #{description}" }.join("\n")
      <<~PROMPT
        You route messages in a multi-agent assistant: pick the one agent best
        suited to handle the user's message.

        The agents:
        #{roster}

        A message may follow up on the previous one ("now add tests for it",
        "why?"). When the message alone doesn't say what it's about and a
        previous agent is given, choose that agent.
      PROMPT
    end

    # The answer must be `{"agent": <one of the names>}`.
    def build_output_schema
      {
        type: "object",
        properties: { agent: { type: "string", enum: @agents.keys.map(&:to_s) } },
        required: ["agent"],
        additionalProperties: false
      }
    end

    def user_turn(message, previous_agent)
      return "<message>\n#{message}\n</message>" unless previous_agent

      "<previous_agent>#{previous_agent}</previous_agent>\n<message>\n#{message}\n</message>"
    end

    # Structured outputs should guarantee a valid name; check anyway, so a
    # surprise can only ever mean "route by keyword", never a crash.
    def agent_named_in(answer)
      parsed = JSON.parse(answer)
      name = parsed["agent"] if parsed.is_a?(Hash)
      @agents.each_key.find { |agent| agent.to_s == name } ||
        raise(RoutingError, "The routing model's answer names no known agent: #{answer.inspect}")
    rescue JSON::ParserError
      raise RoutingError, "The routing model's answer is not JSON: #{answer.inspect}"
    end

    def validate_agents(agents)
      raise ArgumentError, "LLMRouter needs at least one agent" if agents.empty?

      missing = agents.select { |_, description| description.to_s.strip.empty? }.keys
      raise ArgumentError, "No description for agent(s): #{missing.join(', ')}" unless missing.empty?

      agents.to_h { |name, description| [name.to_sym, description] }.freeze
    end
  end
end
