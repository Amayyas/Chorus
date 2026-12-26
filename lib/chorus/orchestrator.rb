# frozen_string_literal: true

require_relative "context"
require_relative "usage"
require_relative "event_sink"
require_relative "keywords"
require_relative "router"
require_relative "llm_router"
require_relative "handoff"
require_relative "step_runner"
require_relative "sources"
require_relative "agents/coder_agent"
require_relative "agents/research_agent"
require_relative "agents/web_search_agent"
require_relative "agents/memory_agent"
require_relative "agents/reviewer_agent"
require_relative "agents/writer_agent"
require_relative "agents/planner_agent"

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
    # @param planner [Chorus::Agents::PlannerAgent, nil] used by #plan; by
    #   default one over this orchestrator's agents, built on first use
    # @param handoffs [Boolean] whether the agent answering a message in
    #   #handle may consult another agent partway through (ADR 0012)
    # @raise [ArgumentError] if `Chorus.configuration.router` is unknown, if
    #   both `context` and `conversation_id` are given, or if
    #   `conversation_id` is given with no store configured
    # Every parameter is an optional keyword with a default, so the count
    # costs callers nothing.
    def initialize(client: Chorus::Client.new, router: nil, context: nil, agents: nil, conversation_id: nil, # rubocop:disable Metrics/ParameterLists
                   planner: nil, handoffs: Chorus.configuration.handoffs)
      raise ArgumentError, "pass either context: or conversation_id:, not both" if context && conversation_id

      @client = client
      @context = context || Chorus::Context.new(conversation_id: conversation_id)
      @agents = agents || default_agents
      @router = router || default_router
      @router_takes_previous_agent = takes_previous_agent?(@router)
      @planner = planner
      @handoffs = handoffs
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
    # With handoffs on (ADR 0012), the agent is also given an `ask_agent`
    # tool: it may consult up to Handoff::MAX_HANDOFFS other agents, which
    # can't consult anyone in turn, and writes the reply from their answers.
    # Only the message and that reply are recorded. A failed consultation
    # fails the whole turn, like any other call.
    #
    # Every API call made for the message (routing, a summary update, the
    # agent's answer, consultations) is counted in its `usage:` (ADR 0015).
    #
    # With a block, the answer is streamed as it's written (ADR 0018): the
    # block receives Chorus::Event::Text events, whose text joined in order
    # is the `response`, and a Chorus::Event::Handoff as each consultation
    # starts. Consulted agents' own text isn't streamed. A
    # Chorus::Event::Search comes as any of these agents searches the web
    # (ADR 0020), if its `call` takes `on_search:`. If the message
    # then fails, nothing is recorded: discard what was shown. An exception
    # raised in the block fails the message the same way.
    #
    # @param user_message [String] the incoming message to handle
    # @yieldparam event [Chorus::Event::Text, Chorus::Event::Handoff,
    #   Chorus::Event::Search] ignore event types you don't know
    # @return [Hash] `{agent: Symbol, response: String, sources: [{url:,
    #   title:, agent:}, ...], usage: Chorus::Usage}`, `sources` being the
    #   web search results the answer and any consulted agent cited
    #   (ADR 0023); with handoffs on, also `handoffs: [{agent:, task:,
    #   response:}, ...]`
    # @raise [Chorus::APIError, Chorus::ResponseError] if an agent's call fails
    def handle(user_message, &block)
      with_usage { handle_message(user_message, EventSink.new(block)) }
    end

    # Splits `user_message` into steps for several agents and answers it
    # from their results (ADR 0011). Never chosen by a router: call it when
    # a request needs more than one agent ("research X, then write code for
    # it").
    #
    # One call plans the steps, each listing the earlier steps it needs
    # (ADR 0016). Each step then runs, in its own thread, as soon as those
    # are done, so independent steps run at the same time; its agent sees
    # its usual view of the conversation plus the results it listed. A last
    # call writes the answer (skipped for a one-step plan). If a step
    # fails, the steps already running finish, no new one starts, and the
    # first error is raised.
    # Only the user's message and that answer are recorded, as one exchange
    # by :planner, once everything has succeeded.
    #
    # Every API call it makes is counted in its `usage:` (ADR 0015).
    #
    # With a block, the answer is streamed as it's written (ADR 0018): the
    # planner's answer, or the step's for a one-step plan, as
    # Chorus::Event::Text events, plus a Chorus::Event::Step as each step
    # starts and finishes, and a Chorus::Event::Search as any step's agent
    # searches the web (ADR 0020). The block may be called from the steps'
    # threads, but never twice at once. If the plan then fails, nothing is recorded.
    #
    # @param user_message [String] the request to plan
    # @yieldparam event [Chorus::Event::Text, Chorus::Event::Step,
    #   Chorus::Event::Search] ignore event types you don't know
    # @return [Hash] `{agent: :planner, response: String, steps: [{agent:,
    #   task:, after:, response:}, ...], sources: [{url:, title:, agent:},
    #   ...], usage: Chorus::Usage}`, the steps in plan order, and the web
    #   search results their answers cited, in step order (ADR 0023)
    # @raise [Chorus::PlanningError] if the plan can't be run
    # @raise [Chorus::APIError, Chorus::ResponseError] if a call fails
    def plan(user_message, &block)
      with_usage { run_plan(user_message, EventSink.new(block)) }
    end

    # @return [Chorus::Agents::PlannerAgent] the planner #plan uses
    def planner
      @planner ||= Chorus::Agents::PlannerAgent.new(client: @client, agents: @agents.transform_values(&:description))
    end

    private

    def handle_message(user_message, events)
      agent_name = route(user_message)
      agent = @agents.fetch(agent_name) { raise ArgumentError, "Unknown agent: #{agent_name}" }
      sources = []
      handoff = handoff_for(agent, agent_name, user_message, events, sources)

      response = answer(agent, agent_name, user_message, handoff, events, sources)

      @context.record_turn(user_message: user_message, response: response, agent: agent_name)

      result = { agent: agent_name, response: response, sources: Sources.unique(sources) }
      result[:handoffs] = handoff ? handoff.handoffs : [] if @handoffs
      result
    end

    def run_plan(user_message, events)
      planner = self.planner
      steps = planner.plan(@context.slice_for(planner.name, user_message))
      sources = steps.map { [] }
      done = run_steps(planner, user_message, steps, events, sources)
      response = done.one? ? done.first.fetch(:response) : events.answer(planner.method(:answer), user_message, done)

      @context.record_turn(user_message: user_message, response: response, agent: planner.name)

      { agent: planner.name, response: response, steps: done, sources: Sources.unique(sources.flatten) }
    end

    # Runs the block in a Chorus::Usage scope and adds it to the block's
    # result as `usage:`.
    def with_usage
      result = nil
      usage = Usage.collect { result = yield }
      result.merge(usage: usage)
    end

    def answer(agent, agent_name, user_message, handoff, events, sources) # rubocop:disable Metrics/ParameterLists
      slice = slice_for(agent, agent_name, user_message)
      options = Sources.options(agent, agent_name, sources)
      if handoff
        options[:extra_tools] = [handoff.tool]
        options[:tool_handler] = handoff
      end
      events.answer(agent.method(:call), slice, agent: agent_name, **options)
    end

    # nil unless handoffs are on, the agent's `call` can take a tool, and
    # there is another agent to consult
    def handoff_for(agent, agent_name, user_message, events, sources)
      return unless @handoffs && Keywords.accepted?(agent.method(:call), :tool_handler)

      handoff = Chorus::Handoff.new(from: agent_name, agents: @agents, request: user_message,
                                    slice_for: method(:slice_for), on_event: (events if events.listening?),
                                    sources: sources)
      handoff if handoff.available?
    end

    # Every step, with its `response`, in plan order. Only a one-step
    # plan's step streams its text: its answer is the plan's. Each step's
    # thread adds its cited sources to its own entry of `sources`.
    def run_steps(planner, user_message, steps, events, sources)
      responses = StepRunner.new(steps).run do |step, earlier, number|
        events.step(step, number, :started)
        response = run_step(planner, user_message, earlier, step, events,
                            stream: steps.one?, sources: sources.fetch(number - 1))
        events.step(step, number, :finished)
        response
      end
      steps.zip(responses).map { |step, response| step.merge(response: response) }
    end

    def run_step(planner, user_message, earlier, step, events, stream:, sources:) # rubocop:disable Metrics/ParameterLists
      agent_name = step.fetch(:agent)
      agent = @agents.fetch(agent_name)
      task = planner.step_task(user_message, earlier, step.fetch(:task))
      events.answer(agent.method(:call), slice_for(agent, agent_name, task),
                    agent: agent_name, stream: stream, **Sources.options(agent, agent_name, sources))
    end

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

    def takes_previous_agent?(router)
      Keywords.accepted?(router.method(:route), :previous_agent)
    end

    def default_router
      case (kind = Chorus.configuration.router)
      when :keyword then Chorus::Router.new(agents: @agents)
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
        reviewer: Chorus::Agents::ReviewerAgent.new(client: @client),
        writer: Chorus::Agents::WriterAgent.new(client: @client)
      }
    end
  end
end
