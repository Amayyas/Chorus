# frozen_string_literal: true

require_relative "transcript"

module Chorus
  # One conversation's running summary (ADR 0013): its text, how many
  # exchanges it covers, and the lock that lets only one update run at a
  # time. A Chorus::Context holds one when summaries are on.
  #
  # Thread-safe. A caller that arrives while an update is running waits for
  # it and reuses the result instead of paying for the same call twice, and
  # the text is only ever replaced by one that covers more exchanges.
  class RunningSummary
    # Exchanges summarized when there is no summary yet, e.g. for a
    # conversation loaded from a store. Older ones are only counted.
    REBUILD_TURNS = 30

    # @param summarizer [#summarize] e.g. a Chorus::Summarizer
    def initialize(summarizer)
      @summarizer = summarizer
      @lock = Mutex.new
      @text = nil
      @covered = 0
    end

    # @param exchanges [Array<Array<Chorus::Context::Message>>] the
    #   conversation so far, grouped into exchanges, oldest first
    # @return [String, nil] a summary covering at least those exchanges, or
    #   nil if there are none or the summary call failed
    def text_for(exchanges)
      @lock.synchronize { @covered >= exchanges.size ? @text : update(exchanges) }
    end

    private

    # Folds the exchanges not covered yet into the summary. With no summary
    # yet, starts from the last REBUILD_TURNS exchanges.
    def update(exchanges)
      new_exchanges = exchanges.drop(@covered)
      max_turns = @text ? new_exchanges.size : REBUILD_TURNS
      updated = @summarizer.summarize(@text, Transcript.lines(new_exchanges, max_turns))
      return unless updated

      @covered = exchanges.size
      @text = updated
    end
  end
end
