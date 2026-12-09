# frozen_string_literal: true

require_relative "event"
require_relative "keywords"

module Chorus
  # @api private
  #
  # The block given to Chorus::Orchestrator#handle or #plan, for one message
  # (ADR 0018). Without a block, it does nothing and nothing is streamed.
  # Safe to share across threads: plan steps run in threads, and the block
  # is never called twice at once.
  class EventSink
    # @param block [Proc, nil]
    def initialize(block)
      @block = block
      @lock = Mutex.new
    end

    # Passes `event` to the block.
    #
    # @param event [Chorus::Event::Text, Chorus::Event::Handoff, Chorus::Event::Step]
    def call(event)
      @lock.synchronize { @block.call(event) } if @block
    end

    # Calls `method` for an answer, streaming its text as
    # Chorus::Event::Text events when `stream` is true. A method that can't
    # take `on_text:`, such as a custom agent's `call`, still streams: its
    # whole answer is passed on once it returns, so the streamed text is
    # always the answer.
    #
    # @return [String] what `method` returns
    def answer(method, *args, stream: true, **options)
      return method.call(*args, **options) unless stream && @block

      on_text = ->(text) { call(Event::Text.new(text: text)) }
      return method.call(*args, on_text: on_text, **options) if Keywords.accepted?(method, :on_text)

      method.call(*args, **options).tap { |text| on_text.call(text) unless text.empty? }
    end

    # @param step [Hash] a plan step, `{agent:, task:, ...}`
    # @param number [Integer] counted from 1
    # @param status [Symbol] :started or :finished
    def step(step, number, status)
      call(Event::Step.new(number: number, agent: step.fetch(:agent), task: step.fetch(:task), status: status))
    end
  end
end
