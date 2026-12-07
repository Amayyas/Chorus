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
    # Any object with `load` and `append` (same signatures) can be a store;
    # see Chorus::Context.
    class FileStore
      # Letters, digits, `_` and `-`: an id can't point outside the directory.
      ID_FORMAT = /\A[\w-]{1,128}\z/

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
        path = path_for(conversation_id)
        return [] unless File.exist?(path)

        File.open(path) do |file|
          file.flock(File::LOCK_SH)
          complete_lines(file.read).flat_map { |line| JSON.parse(line).fetch("messages") }
        end
      end

      # Saves `messages` together, as one line.
      #
      # @param conversation_id [String]
      # @param messages [Array<Hash>] each with `role`, `content`, `agent`
      #   and `timestamp`
      # @return [void]
      # @raise [ArgumentError] if the id isn't valid
      def append(conversation_id, messages)
        line = "#{JSON.generate(messages: messages)}\n"
        File.open(path_for(conversation_id), "a") do |file|
          file.flock(File::LOCK_EX)
          file.write(line)
          file.flush
        end
      end

      # Removes a conversation; does nothing if it doesn't exist.
      #
      # @param conversation_id [String]
      # @return [void]
      # @raise [ArgumentError] if the id isn't valid
      def delete(conversation_id)
        FileUtils.rm_f(path_for(conversation_id))
      end

      private

      def path_for(conversation_id)
        unless conversation_id.is_a?(String) && ID_FORMAT.match?(conversation_id)
          raise ArgumentError, "conversation_id must be 1-128 letters, digits, _ or -, got #{conversation_id.inspect}"
        end

        File.join(@directory, "#{conversation_id}.jsonl")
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
