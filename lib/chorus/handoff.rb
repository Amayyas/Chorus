# frozen_string_literal: true

require_relative "errors"
require_relative "event"
require_relative "keywords"
require_relative "sources"

module Chorus
  # One turn's handoffs (ADR 0012): the `ask_agent` tool offered to the agent
  # answering a message, and the handler that runs it. When that agent calls
  # the tool, the named agent answers the task it was handed, and its answer
  # goes back to the first agent as the tool's result.
  #
  # Built by Chorus::Orchestrator#handle for one turn; not shared across
  # threads.
  class Handoff
    TOOL_NAME = "ask_agent"

    # Handoffs allowed in one turn. Past that, the tool returns an error
    # result asking the agent to answer with what it has.
    MAX_HANDOFFS = 3

    LIMIT_MESSAGE = "No more handoffs in this turn: answer with what you have."

    # @return [Array<Hash>] the handoffs made so far, `{agent:, task:, response:}`
    attr_reader :handoffs

    # @param from [Symbol] the agent answering the message
    # @param agents [Hash{Symbol => #call}] the orchestrator's agents
    # @param request [String] the user's message
    # @param slice_for [#call] builds an agent's view for a task:
    #   `(agent, agent_name, task) -> Array<Hash>`
    # @param on_event [#call, nil] receives a Chorus::Event::Handoff as each
    #   consultation starts (ADR 0018), then a Chorus::Event::Search for each
    #   web search the consulted agent makes, if its `call` takes
    #   `on_search:` (ADR 0020)
    # @param sources [Array<Hash>] where each consulted agent's cited
    #   sources go, if its `call` takes `on_source:` (ADR 0023)
    def initialize(from:, agents:, request:, slice_for:, on_event: nil, sources: []) # rubocop:disable Metrics/ParameterLists
      @others = agents.except(from)
      @request = request
      @slice_for = slice_for
      @on_event = on_event
      @sources = sources
      @handoffs = []
    end

    # @return [Boolean] whether there is anyone to hand off to
    def available?
      @others.any?
    end

    # @return [Hash] the `ask_agent` tool definition, its `agent` limited to
    #   the other agents
    def tool
      {
        name: TOOL_NAME,
        description: tool_description,
        strict: true,
        input_schema: {
          type: "object",
          properties: {
            agent: { type: "string", enum: @others.keys.map(&:to_s) },
            task: { type: "string", description: "What the agent should do, written so it makes sense on its own." }
          },
          required: %w[agent task],
          additionalProperties: false
        }
      }
    end

    # Runs one `ask_agent` call: the tool handler given to Chorus::Client#chat.
    #
    # @param name [String] the tool called
    # @param input [Hash] its input, `{agent:, task:}` (symbol or string keys)
    # @return [String] the consulted agent's answer
    # @raise [Chorus::ToolError] for another tool, an unknown agent or a
    #   blank task, or once MAX_HANDOFFS handoffs have been made; the model
    #   reads the message and carries on
    def call(name, input)
      raise ToolError, "Unknown tool: #{name}" unless name == TOOL_NAME
      raise ToolError, LIMIT_MESSAGE if @handoffs.size == MAX_HANDOFFS

      agent_name, task = agent_and_task(input)
      agent = @others.fetch(agent_name)
      @on_event&.call(Event::Handoff.new(agent: agent_name, task: task))
      response = agent.call(@slice_for.call(agent, agent_name, handed_task(task)), **searches(agent, agent_name),
                            **Sources.options(agent, agent_name, @sources))
      @handoffs << { agent: agent_name, task: task, response: response }
      response
    end

    private

    def searches(agent, agent_name)
      return {} unless @on_event && Keywords.accepted?(agent.method(:call), :on_search)

      { on_search: ->(query) { @on_event.call(Event::Search.new(query: query, agent: agent_name)) } }
    end

    # The same shape as a plan step's task (ADR 0011).
    def handed_task(task)
      "<request>\n#{@request}\n</request>\n\n<task>\n#{task}\n</task>"
    end

    def agent_and_task(input)
      input = input.transform_keys(&:to_s)
      agent_name = @others.each_key.find { |name| name.to_s == input["agent"] }
      raise ToolError, "Unknown agent: #{input['agent'].inspect}" unless agent_name

      task = input["task"]
      raise ToolError, "The task is empty" unless task.is_a?(String) && !task.strip.empty?

      [agent_name, task]
    end

    def tool_description
      roster = @others.map do |name, agent|
        description = agent.description if agent.respond_to?(:description)
        description ? "- #{name}: #{description}" : "- #{name}"
      end
      <<~DESCRIPTION.chomp
        Ask another agent to carry out a task, and get its answer back to use
        in yours. Use it only when another agent is clearly better placed for
        part of the request; you can consult at most #{MAX_HANDOFFS} times.
        The agent sees the user's request and your task, but not your answer
        so far. The agents:
        #{roster.join("\n")}
      DESCRIPTION
    end
  end
end
