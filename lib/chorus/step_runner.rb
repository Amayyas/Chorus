# frozen_string_literal: true

module Chorus
  # Runs a plan's steps (ADR 0016): each in its own thread, as soon as every
  # step it lists in `after` is done. A plan in which each step needs the
  # one before it therefore runs in order.
  #
  # When a step raises, the steps already running finish (a thread can't be
  # stopped safely mid-request), no new step starts, and the first error is
  # raised. Threads started here inherit the caller's Chorus::Usage scope.
  #
  # One runner per plan: `run` keeps its progress in the runner.
  class StepRunner
    # @param steps [Array<Hash>] `{agent:, task:, after:}`, as
    #   Chorus::Agents::PlannerAgent#plan returns them: `after` only names
    #   earlier steps, counted from 1
    def initialize(steps)
      @steps = steps
    end

    # @yield [step, earlier] runs one step, in its own thread
    # @yieldparam step [Hash] the step to run
    # @yieldparam earlier [Array<Hash>] the steps it lists in `after`, each
    #   with its `number` (counted from 1) and `response`
    # @yieldparam number [Integer] the step's own number, counted from 1
    # @yieldreturn [String] the step's result
    # @return [Array<String>] every step's result, in plan order
    # @raise the first error a step raised
    def run(&)
      @results = {}
      @finished = Queue.new
      @pending = 0...@steps.size
      @running = 0
      @error = nil
      loop do
        start_ready(&) unless @error
        break if @running.zero?

        finish(*@finished.pop)
      end
      raise @error if @error

      @results.fetch_values(*0...@steps.size)
    end

    private

    def start_ready(&)
      ready, @pending = @pending.partition { |index| ready?(index) }
      ready.each { |index| start(index, &) }
      @running += ready.size
    end

    def finish(index, response, failure)
      @running -= 1
      if failure
        @error ||= failure
      else
        @results[index] = response
      end
    end

    def ready?(index)
      @steps.fetch(index).fetch(:after).all? { |number| @results.key?(number - 1) }
    end

    # Hands the step its earlier results, built here rather than in the
    # thread, so only this thread ever touches @results.
    def start(index)
      step = @steps.fetch(index)
      earlier = step.fetch(:after).map do |number|
        @steps.fetch(number - 1).merge(number: number, response: @results.fetch(number - 1))
      end
      Thread.new do
        @finished << [index, yield(step, earlier, index + 1), nil]
      rescue Exception => e # rubocop:disable Lint/RescueException -- re-raised in the calling thread
        @finished << [index, nil, e]
      end
    end
  end
end
