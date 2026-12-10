# frozen_string_literal: true

require "json"

module Chorus
  # What a message's API calls used (ADR 0015): every call, with its
  # purpose, agent and model, and their totals.
  #
  # `Usage.collect { ... }` opens a scope: every Chorus::Client call made in
  # the block, or in a thread started inside it, is added to it, and to any
  # scope around it. Orchestrator#handle and #plan open one per message and
  # return it as `usage:`.
  #
  # Safe to add to from several threads.
  class Usage
    # The counts every call reports, and Usage totals.
    FIELDS = %i[input_tokens output_tokens cache_creation_input_tokens cache_read_input_tokens
                web_search_requests web_fetch_requests].freeze

    # The FIELDS a response reports per model, in `usage.iterations` too.
    TOKEN_FIELDS = FIELDS.first(4).freeze
    private_constant :TOKEN_FIELDS

    # Where the open scope is kept (Fiber storage, which new threads copy).
    STORAGE_KEY = :chorus_usage
    private_constant :STORAGE_KEY

    # What one Client#chat call used, for one model: a call answered partly
    # by a fallback model gives one Call per model.
    #
    # `purpose` is :agent (an agent's answer, including handoffs, plan steps
    # and the planner's answer), :plan, :router, :summary or :merge; `agent`
    # is the agent's name, or nil.
    #
    # `partial` is true when a response it counts failed partway through
    # (ADR 0021): its input and cache tokens are exact, but its output
    # tokens are a lower bound, and its server tool requests may be
    # missing. It defaults to false.
    Call = Data.define(:purpose, :agent, :model, *FIELDS, :partial) do
      # @param responses [Array] the SDK responses of one call, each with
      #   `model` and `usage`
      # @param partial [#model, #usage, nil] the usage of the response that
      #   failed partway through, ending the call, if one did
      # @param purpose [Symbol]
      # @param agent [Symbol, nil]
      # @return [Array<Call>] one per model, in the order they first answered
      def self.from(responses, purpose:, agent:, partial: nil)
        tallies = Hash.new { |hash, model| hash[model] = FIELDS.to_h { |field| [field, 0] } }
        responses.each { |response| tally(tallies, response) }
        cut_short = partial ? tally(tallies, partial) : []
        tallies.map do |model, counts|
          new(purpose: purpose, agent: agent, model: model, **counts, partial: cut_short.include?(model))
        end
      end

      def initialize(partial: false, **)
        super
      end

      # Tokens go to the model of each `usage.iterations` entry when there
      # are some (the top-level totals would count them twice), otherwise to
      # the response's model. Server tool requests are only reported at the
      # top level, for the response's model.
      #
      # @return [Array<String>] the models given tokens
      def self.tally(tallies, response)
        usage = response.usage
        models = parts_of(usage).map do |part|
          model = model_of(part, response)
          TOKEN_FIELDS.each { |field| tallies[model][field] += part.public_send(field).to_i }
          model
        end
        add_server_tools(tallies, response.model.to_s, usage.server_tool_use)
        models
      end

      def self.parts_of(usage)
        iterations = usage.iterations.to_a
        iterations.empty? ? [usage] : iterations
      end

      def self.add_server_tools(tallies, model, server_tool_use)
        return unless server_tool_use

        tallies[model][:web_search_requests] += server_tool_use.web_search_requests
        tallies[model][:web_fetch_requests] += server_tool_use.web_fetch_requests
      end

      def self.model_of(part, response)
        model = part.model if part.respond_to?(:model)
        (model || response.model).to_s
      end

      private_class_method :tally, :parts_of, :add_server_tools, :model_of

      # @return [Hash] `to_h`, which ActiveSupport's JSON encoding uses
      #   rather than this object's (empty) instance variables
      def as_json(*) = to_h
    end

    # Runs the block in a new scope.
    #
    # @yield the calls to count
    # @return [Usage] every call made in the block, once it has returned or
    #   raised
    def self.collect
      usage = new(Fiber[STORAGE_KEY])
      Fiber[STORAGE_KEY] = usage
      begin
        yield
      ensure
        Fiber[STORAGE_KEY] = usage.parent
      end
      usage
    end

    # Adds `call` to the open scope and every scope around it; does nothing
    # outside a scope. Called by Chorus::Client.
    #
    # @param call [Call]
    # @return [void]
    def self.record(call)
      scope = Fiber[STORAGE_KEY]
      while scope
        scope.add(call)
        scope = scope.parent
      end
    end

    # @return [Usage, nil] the scope this one was opened in
    # @api private
    attr_reader :parent

    # @param parent [Usage, nil] the scope this one is opened in
    # @api private
    def initialize(parent)
      @parent = parent
      @lock = Mutex.new
      @calls = []
    end

    # @param call [Call]
    # @return [void]
    # @api private
    def add(call)
      @lock.synchronize { @calls << call }
    end

    # @return [Array<Call>] every call, in the order they ended
    def calls
      @lock.synchronize { @calls.dup }
    end

    FIELDS.each do |field|
      # @return [Integer] this count, summed over every call
      define_method(field) { calls.sum(&field) }
    end

    # @return [Hash{String => Hash{Symbol => Integer}}] each model's totals,
    #   e.g. to price them
    def by_model
      totals_by_model(calls)
    end

    # @return [Hash] the totals, `by_model` and every call, as plain values
    def to_h
      all = calls
      totals(all).merge(by_model: totals_by_model(all), calls: all.map(&:to_h))
    end

    # @return [String] `to_h` as JSON, so a result with `usage:` can be
    #   written out as is
    def to_json(*)
      to_h.to_json(*)
    end

    # @return [Hash] `to_h`, which ActiveSupport's JSON encoding (as in
    #   Rails' `render json:`) uses rather than this object's instance
    #   variables
    def as_json(*) = to_h

    private

    def totals(calls)
      FIELDS.to_h { |field| [field, calls.sum(&field)] }
    end

    def totals_by_model(calls)
      calls.group_by(&:model).transform_values { |model_calls| totals(model_calls) }
    end
  end
end
