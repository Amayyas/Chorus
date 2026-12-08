# frozen_string_literal: true

require_relative "context"
require_relative "router"
require_relative "llm_router"
require_relative "agents/coder_agent"
require_relative "agents/research_agent"
require_relative "agents/web_search_agent"
require_relative "agents/memory_agent"
require_relative "agents/reviewer_agent"

module Chorus
  # Main entry point of Chorus. Ties together the Router, Context and Agents:
  # for every incoming user message it picks an agent, builds that agent's
  # context slice, calls it, and records the response.
  class Orchestrator
    # @return [Chorus::Context] the shared conversation state
    attr_reader :context

    # @param client [Chorus::Client] API client shared by all agents
    # @param router [#route, nil] decides which agent handles a message
    #   (Chorus::Router, Chorus::LLMRouter or your own). By default, the one
    #   `Chorus.configuration.router` names, over this orchestrator's agents.
    # @param context [Chorus::Context, nil] shared conversation state; by
    #   default a new Context (loaded from the store if `conversation_id` is
    #   given)
    # @param agents [Hash{Symbol => Chorus::Agent}] agent name => agent instance
    # @param conversation_id [String, nil] continue this saved conversation,
    #   through `Chorus.configuration.store` (ADR 0008)
    # @raise [ArgumentError] if `Chorus.configuration.router` is unknown, if
    #   both `context` and `conversation_id` are given, or if
    #   `conversation_id` is given with no store configured
    def initialize(client: Chorus::Client.new, router: nil, context: nil, agents: nil, conversation_id: nil)
      raise ArgumentError, "pass either context: or conversation_id:, not both" if context && conversation_id

      @client = client
      @context = context || Chorus::Context.new(conversation_id: conversation_id)
      @agents = agents || default_agents
      @router = router || default_router
      @router_takes_previous_agent = takes_previous_agent?(@router)
    end

    # The turn (user message + response) is recorded in the context only once
    # the agent has answered. If the agent raises — an API error, a refusal, a
    # cut-off answer — the context is left exactly as it was, so the caller
    # can retry the same message without leaving a half-recorded turn behind.
    #
    # Safe to call from several threads at once (ADR 0005). The API call runs
    # outside any lock, so concurrent messages are answered in parallel; each
    # one's slice is built from the turns already recorded when it arrived,
    # and its turn is recorded, as one unit, once its reply comes back.
    #
    # @param user_message [String] the incoming message to handle
    # @return [Hash] `{agent: Symbol, response: String}`
    # @raise [Chorus::APIError, Chorus::ResponseError] if the agent's call fails
    def handle(user_message)
      agent_name = route(user_message)
      agent = @agents.fetch(agent_name) { raise ArgumentError, "Unknown agent: #{agent_name}" }

      response = agent.call(slice_for(agent, agent_name, user_message))

      @context.record_turn(user_message: user_message, response: response, agent: agent_name)

      { agent: agent_name, response: response }
    end

    private

    # The agent builds its own view if it can (Agent#slice_from); a custom
    # agent object that can't gets the usual slice.
    def slice_for(agent, agent_name, user_message)
      return agent.slice_from(@context, user_message) if agent.respond_to?(:slice_from)

      @context.slice_for(agent_name, user_message)
    end

    # Tells the router which agent answered the last turn, so a follow-up can
    # stay with it, unless the router is a custom one whose `route` takes
    # only the message.
    def route(user_message)
      return @router.route(user_message) unless @router_takes_previous_agent

      @router.route(user_message, previous_agent: @context.last_agent)
    end

    KEYWORD_PARAMETER_TYPES = %i[key keyreq].freeze
    private_constant :KEYWORD_PARAMETER_TYPES

    def takes_previous_agent?(router)
      router.method(:route).parameters.any? do |type, name|
        type == :keyrest || (name == :previous_agent && KEYWORD_PARAMETER_TYPES.include?(type))
      end
    end

    def default_router
      case (kind = Chorus.configuration.router)
      when :keyword then Chorus::Router.new
      when :llm then Chorus::LLMRouter.new(agents: @agents.transform_values(&:description))
      else raise ArgumentError, "Chorus.configuration.router must be :keyword or :llm, got #{kind.inspect}"
      end
    end

    def default_agents
      {
        coder: Chorus::Agents::CoderAgent.new(client: @client),
        research: Chorus::Agents::ResearchAgent.new(client: @client),
        web: Chorus::Agents::WebSearchAgent.new(client: @client),
        memory: Chorus::Agents::MemoryAgent.new(client: @client),
        reviewer: Chorus::Agents::ReviewerAgent.new(client: @client)
      }
    end
  end
end
