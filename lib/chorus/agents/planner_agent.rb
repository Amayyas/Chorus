# frozen_string_literal: true

require "json"
require_relative "../agent"
require_relative "../errors"

module Chorus
  module Agents
    # Splits a request into steps for the orchestrator's other agents, then
    # writes one answer from their results (ADR 0011). Used only by
    # Chorus::Orchestrator#plan: it isn't one of the routed agents, so no
    # router ever picks it.
    #
    # Safe to share across threads: it holds no per-request state.
    class PlannerAgent < Chorus::Agent
      DEFAULT_MAX_STEPS = 5

      # The plan is a short JSON list; the rest leaves room for the model's
      # (adaptive) thinking.
      PLAN_MAX_TOKENS = 8_000

      # The system prompt for writing the answer once every step has run.
      ANSWER_PROMPT = <<~PROMPT
        You are Chorus's planner. You split the user's request into steps,
        and other agents carried them out. You are given the request, then
        each step's task, the agent that handled it and its result. Write
        the answer to the request from those results, as if you had done
        the work yourself: keep everything the user needs (code, figures,
        sources), drop repetition, and don't describe the steps. If a result
        is missing something the request asked for, say so.
      PROMPT

      DESCRIPTION = "Splits a request into steps for the other agents, then writes one answer from their results."

      # @return [Hash{Symbol => String}] the agents a plan can use, with the
      #   description the planning model reads for each
      attr_reader :agents

      # @return [Integer] the most steps a plan may have
      attr_reader :max_steps

      # @param client [Chorus::Client] the API client used to talk to Claude
      # @param agents [Hash{Symbol => String}] agent name => one-line
      #   description of what that agent handles
      # @param max_steps [Integer] the most steps a plan may have (1 or more)
      # @raise [ArgumentError] if `agents` is empty, a description is
      #   missing, or `max_steps` is not a positive Integer
      def initialize(client:, agents:, max_steps: DEFAULT_MAX_STEPS)
        super(client: client)
        unless max_steps.is_a?(Integer) && max_steps.positive?
          raise ArgumentError, "max_steps must be an Integer >= 1, got #{max_steps.inspect}"
        end

        @agents = validate_agents(agents)
        @max_steps = max_steps
        @name = :planner
        @description = DESCRIPTION
        @system_prompt = build_system_prompt
        @output_schema = build_output_schema
      end

      # Asks the model for a plan.
      #
      # @param slice [Array<Hash>] the planner's slice of the conversation,
      #   ending with the request
      # @return [Array<Hash>] `[{agent: Symbol, task: String}, ...]`, 1 to
      #   `max_steps` steps
      # @raise [Chorus::PlanningError] if the answer isn't a plan Chorus can run
      def plan(slice)
        answer = @client.chat(system_prompt: system_prompt, messages: slice, max_tokens: PLAN_MAX_TOKENS,
                              output_schema: @output_schema, purpose: :plan, agent: name)
        steps_in(answer)
      end

      # What a step's agent is asked: the original request, the results of
      # the steps before it, then its own task.
      #
      # @param request [String] the user's request
      # @param done [Array<Hash>] the earlier steps, `{agent:, task:, response:}`
      # @param task [String] this step's task
      # @return [String]
      def step_task(request, done, task)
        parts = ["<request>\n#{request}\n</request>"]
        parts << "<earlier_steps>\n#{steps_text(done)}\n</earlier_steps>" unless done.empty?
        parts << "<task>\n#{task}\n</task>"
        parts.join("\n\n")
      end

      # Writes one answer to `request` from the steps' results.
      #
      # @param request [String] the user's request
      # @param steps [Array<Hash>] every step, `{agent:, task:, response:}`
      # @return [String]
      def answer(request, steps)
        content = "<request>\n#{request}\n</request>\n\n<steps>\n#{steps_text(steps)}\n</steps>"
        @client.chat(system_prompt: ANSWER_PROMPT, messages: [{ role: "user", content: content }], agent: name)
      end

      private

      def validate_agents(agents)
        raise ArgumentError, "PlannerAgent needs at least one agent" if agents.empty?

        missing = agents.select { |_, description| description.to_s.strip.empty? }.keys
        raise ArgumentError, "No description for agent(s): #{missing.join(', ')}" unless missing.empty?

        agents.to_h { |name, description| [name.to_sym, description] }.freeze
      end

      def build_system_prompt
        roster = @agents.map { |name, description| "- #{name}: #{description}" }.join("\n")
        <<~PROMPT
          You are Chorus's planner. You split the user's latest request into
          steps, each carried out by one of these agents:
          #{roster}

          Use as few steps as the request needs, and at most #{@max_steps}. Each
          step's result is passed on to the steps after it. Write each task so
          it makes sense on its own: the agent that carries it out sees the
          user's request and the earlier results, but not this plan. You may
          be given earlier parts of the conversation; plan the latest request.
        PROMPT
      end

      # The answer must be `{"steps": [{"agent": <a name>, "task": "..."}]}`.
      # Structured outputs can't limit an array's length, so `steps_in`
      # checks it.
      def build_output_schema
        step = {
          type: "object",
          properties: { agent: { type: "string", enum: @agents.keys.map(&:to_s) }, task: { type: "string" } },
          required: %w[agent task],
          additionalProperties: false
        }
        { type: "object", properties: { steps: { type: "array", items: step } },
          required: ["steps"], additionalProperties: false }
      end

      def steps_in(answer)
        parsed = JSON.parse(answer)
        steps = parsed["steps"] if parsed.is_a?(Hash)
        raise PlanningError, "The plan has no steps: #{answer.inspect}" unless steps.is_a?(Array) && steps.any?
        if steps.size > @max_steps
          raise PlanningError, "The plan has #{steps.size} steps, more than #{@max_steps}: #{answer.inspect}"
        end

        steps.map { |step| step_in(step, answer) }
      rescue JSON::ParserError
        raise PlanningError, "The plan is not JSON: #{answer.inspect}"
      end

      def step_in(step, answer)
        agent = @agents.each_key.find { |name| name.to_s == step["agent"] } if step.is_a?(Hash)
        task = step["task"] if agent
        unless task.is_a?(String) && !task.strip.empty?
          raise PlanningError, "A step names no known agent or has no task: #{answer.inspect}"
        end

        { agent: agent, task: task }
      end

      def steps_text(steps)
        steps.each_with_index.map do |step, index|
          %(<step number="#{index + 1}" agent="#{step[:agent]}">\n<task>\n#{step[:task]}\n</task>\n) +
            "<result>\n#{step[:response]}\n</result>\n</step>"
        end.join("\n")
      end
    end
  end
end
