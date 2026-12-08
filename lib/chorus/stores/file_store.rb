# frozen_string_literal: true

require "fileutils"
require "json"

module Chorus
  module Stores
    # Saves each conversation as a JSON Lines file, `<directory>/<id>.jsonl`
    # (ADR 0008). Every `append` writes one line, `{"messages": [...]}`, in a
    # single write, holding an exclusive file lock. That way threads and
    # processes sharing the directory can't interleave writes, and an
    # exchange is never split.
    #
    # With summaries on, it also saves each finished summary (ADR 0014) as
    # one line of `<directory>/<id>.summaries.jsonl`, the same way.
    #
    # Any object with `load` and `append` (same signatures) can be a store;
    # see Chorus::Context. `append_summary` and `load_summaries` are
    # optional: without them, summaries are kept in memory only.
    class FileStore
      # Letters, digits, `_` and `-`: an id can't point outside the directory.
      ID_FORMAT = /\A[\w-]{1,128}\z/

      MESSAGES_EXTENSION = ".jsonl"

      # Ids can't contain a dot, so no id's messages file can be named like
      # another id's summaries file.
      SUMMARIES_EXTENSION = ".summaries.jsonl"

      # @return [String] where conversation files live
      attr_reader :directory

      # @param directory [String] created if it doesn't exist
      def initialize(directory)
        @directory = File.expand_path(directory)
        FileUtils.mkdir_p(@directory)
      end

      # @param conversation_id [String]
      # @return [Array<Hash>] the saved messages, oldest first, each with
      #   `"role"`, `"content"`, `"agent"` and `"timestamp"`; `[]` for a
      #   conversation that has none
      # @raise [ArgumentError] if the id isn't valid
      def load(conversation_id)
        read_lines(path_for(conversation_id)).flat_map { |line| JSON.parse(line).fetch("messages") }
      end

      # Saves `messages` together, as one line.
      #
      # @param conversation_id [String]
      # @param messages [Array<Hash>] each with `role`, `content`, `agent`
      #   and `timestamp`
      # @return [void]
      # @raise [ArgumentError] if the id isn't valid
      def append(conversation_id, messages)
        append_line(path_for(conversation_id), JSON.generate(messages: messages))
      end

      # @param conversation_id [String]
      # @return [Array<Hash>] the saved summaries, in the order they were
      #   saved, each with `"level"`, `"from"`, `"to"` and `"text"`; `[]` if
      #   there are none
      # @raise [ArgumentError] if the id isn't valid
      def load_summaries(conversation_id)
        read_lines(path_for(conversation_id, SUMMARIES_EXTENSION)).map { |line| JSON.parse(line) }
      end

      # Saves one finished summary, as one line.
      #
      # @param conversation_id [String]
      # @param summary [Hash] `level`, `from`, `to` and `text`
      # @return [void]
      # @raise [ArgumentError] if the id isn't valid
      def append_summary(conversation_id, summary)
        append_line(path_for(conversation_id, SUMMARIES_EXTENSION), JSON.generate(summary))
      end

      # Removes a conversation and its summaries; does nothing if they
      # don't exist.
      #
      # @param conversation_id [String]
      # @return [void]
      # @raise [ArgumentError] if the id isn't valid
      def delete(conversation_id)
        FileUtils.rm_f([path_for(conversation_id), path_for(conversation_id, SUMMARIES_EXTENSION)])
      end

      private

      def path_for(conversation_id, extension = MESSAGES_EXTENSION)
        unless conversation_id.is_a?(String) && ID_FORMAT.match?(conversation_id)
          raise ArgumentError, "conversation_id must be 1-128 letters, digits, _ or -, got #{conversation_id.inspect}"
        end

        File.join(@directory, "#{conversation_id}#{extension}")
      end

      def read_lines(path)
        return [] unless File.exist?(path)

        File.open(path) do |file|
          file.flock(File::LOCK_SH)
          complete_lines(file.read)
        end
      end

      def append_line(path, json)
        File.open(path, "a") do |file|
          file.flock(File::LOCK_EX)
          file.write("#{json}\n")
          file.flush
        end
      end

      # Every line but a final one with no newline: that can only be a write
      # cut short by a crash, and its exchange was never fully saved.
      def complete_lines(text)
        lines = text.lines
        lines.pop unless lines.empty? || lines.last.end_with?("\n")
        lines
      end
    end
  end
end
