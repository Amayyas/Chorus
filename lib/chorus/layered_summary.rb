# frozen_string_literal: true

require_relative "transcript"

module Chorus
  # One conversation's layered summary (ADR 0014). A Chorus::Context holds
  # one when summaries are on.
  #
  # The conversation is summarized in blocks. The newest, open block keeps a
  # running summary: each update folds the newly recorded exchanges into it,
  # in one call. Once it covers BLOCK_SIZE exchanges it is sealed, never to
  # be rewritten, and a new block opens. Sealed summaries are level 1; every
  # MERGE_COUNT summaries of one level are merged, in one call, into one
  # summary of the next level, which takes their place.
  #
  # It knows nothing about stores: it starts from the summaries it's given,
  # and hands each one it seals or merges to a callable before using it.
  #
  # Thread-safe. Only one update runs at a time: a caller that arrives
  # during one waits for it and reuses the result instead of paying for the
  # same call twice.
  class LayeredSummary
    # Exchanges summarized when the open block is empty and there is more
    # to catch up on, e.g. for a conversation loaded from a store that
    # doesn't save summaries. Older ones are only counted.
    REBUILD_TURNS = 30

    # Exchanges a block covers before it's sealed.
    BLOCK_SIZE = 10

    # Summaries of one level merged into one of the next.
    MERGE_COUNT = 5

    # One summary: `level` 1 for a block's (sealed or still open), more for
    # a merged one. `from` and `to` are the exchanges it covers,
    # counted from 1, both included.
    Summary = Data.define(:level, :from, :to, :text) do
      # @param saved [Hash] `level`, `from`, `to` and `text`, with string or
      #   symbol keys, as a store's `load_summaries` returns them
      # @return [Summary]
      def self.load(saved)
        saved = saved.transform_keys(&:to_s)
        new(level: saved.fetch("level"), from: saved.fetch("from"), to: saved.fetch("to"), text: saved.fetch("text"))
      end

      # @return [String] the summary, labeled with the exchanges it covers
      def labeled = "#{from == to ? "Exchange #{from}" : "Exchanges #{from}–#{to}"}: #{text}"

      # @return [Integer] how many exchanges it covers
      def size = to - from + 1

      # @return [Boolean] whether it covers every exchange `other` covers,
      #   and more
      def contains?(other) = from <= other.from && other.to <= to && size > other.size
    end

    # @param summarizer [#summarize, #merge] e.g. a Chorus::Summarizer
    # @param saved [Array<Hash>] sealed and merged summaries saved earlier,
    #   in any order, each with `level`, `from`, `to` and `text`. A summary
    #   that another one contains is dropped, as is a repeated one.
    # @param save [#call, nil] called with each summary it seals or merges,
    #   as a Hash like those in `saved`, before it's used. If it raises, the
    #   summary isn't used and the error propagates.
    def initialize(summarizer, saved: [], save: nil)
      @summarizer = summarizer
      @save = save
      @lock = Mutex.new
      @finished = restore(saved)
    end

    # @param exchanges [Array<Array<Chorus::Context::Message>>] the
    #   conversation so far, grouped into exchanges, oldest first
    # @return [String, nil] the summaries, oldest first, covering at least
    #   those exchanges; nil if there are none, or if the call to fold the
    #   new exchanges in failed
    def text_for(exchanges)
      @lock.synchronize { covered >= exchanges.size ? view : update(exchanges) }
    end

    private

    def restore(saved)
      summaries = saved.map { |hash| Summary.load(hash) }.reverse.uniq { |summary| [summary.from, summary.to] }
      summaries.reject { |summary| summaries.any? { |other| other.contains?(summary) } }.sort_by(&:from)
    end

    # How many exchanges the summaries cover.
    def covered
      (@open || @finished.last)&.to || 0
    end

    # Folds the exchanges not covered yet into the open block, seals it if
    # it's full and merges whatever level is full. Returns nil if the fold
    # failed; the next update tries again, as it does a failed merge.
    def update(exchanges)
      return unless fold(exchanges)

      seal if @open.size >= BLOCK_SIZE
      merge_full_levels
      view
    end

    def fold(exchanges)
      new_exchanges = exchanges.drop(covered)
      new_exchanges = new_exchanges.last(REBUILD_TURNS) unless @open
      text = @summarizer.summarize(@open&.text, Transcript.lines(new_exchanges, new_exchanges.size))
      return unless text

      from = @open ? @open.from : exchanges.size - new_exchanges.size + 1
      @open = Summary.new(level: 1, from: from, to: exchanges.size, text: text)
    end

    def seal
      @save&.call(@open.to_h)
      @finished << @open
      @open = nil
    end

    # Merges MERGE_COUNT consecutive summaries of one level into one of the
    # next, oldest first, until no level has that many or a merge fails.
    # Levels never rise from oldest to newest, so a merged summary takes
    # its parts' place in order.
    def merge_full_levels
      while (start = full_run_start)
        group = @finished[start, MERGE_COUNT]
        text = @summarizer.merge(group.map(&:labeled))
        return unless text

        merged = Summary.new(level: group.first.level + 1, from: group.first.from, to: group.last.to, text: text)
        @save&.call(merged.to_h)
        @finished[start, MERGE_COUNT] = merged
      end
    end

    # Where the oldest run of at least MERGE_COUNT consecutive summaries of
    # one level starts, or nil if there is none.
    def full_run_start
      runs = @finished.chunk_while { |summary, after| summary.level == after.level }.to_a
      full = runs.index { |run| run.size >= MERGE_COUNT }
      runs.first(full).sum(&:size) if full
    end

    def view
      summaries = @finished + [@open].compact
      return if summaries.empty?

      lines = summaries.map(&:labeled)
      skipped = summaries.first.from - 1
      lines.unshift("(#{skipped} earlier exchange#{'s' unless skipped == 1} not summarized)") if skipped.positive?
      lines.join("\n\n")
    end
  end
end
