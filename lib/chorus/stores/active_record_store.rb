# frozen_string_literal: true

require "json"

module Chorus
  module Stores
    # Saves conversations in the app's database through ActiveRecord
    # (ADR 0017), for apps on more than one machine. Not loaded by
    # `require "chorus"`:
    #
    #   require "chorus/stores/active_record_store"
    #   Chorus.configure { |config| config.store = Chorus::Stores::ActiveRecordStore.new }
    #
    # ActiveRecord (7.1 or later) isn't a dependency of the gem: the app
    # brings its own. The tables come from a migration in the app (see the
    # README) or from ActiveRecordStore.create_tables.
    #
    # Each `append` inserts one row of `chorus_exchanges`, holding the
    # messages as JSON, so an exchange is saved whole or not at all and
    # writers on any number of machines can't interleave it. Each finished
    # summary (ADR 0014) is one row of `chorus_summaries`.
    #
    # Safe to share across threads: every call checks a connection out of
    # the pool and gives it back, unless the thread already holds one.
    class ActiveRecordStore
      MINIMUM_ACTIVE_RECORD = "7.1"

      # The longest conversation id, the size of the `conversation_id` column.
      MAX_ID_LENGTH = 255

      EXCHANGES_TABLE = "chorus_exchanges"
      SUMMARIES_TABLE = "chorus_summaries"

      # Creates both tables, unless they exist, as the README's migration
      # does: for apps without migrations, and for tests.
      #
      # @param base [Class] ActiveRecord::Base, or the abstract class whose
      #   database the tables go in
      # @return [void]
      def self.create_tables(base: ActiveRecord::Base)
        base.connection_pool.with_connection do |connection|
          { EXCHANGES_TABLE => :messages, SUMMARIES_TABLE => :summary }.each do |table, column|
            connection.create_table(table, if_not_exists: true) do |t|
              t.string :conversation_id, limit: MAX_ID_LENGTH, null: false
              t.text column, null: false
              t.datetime :created_at, null: false
              t.index %i[conversation_id id]
            end
          end
        end
      end

      # Loads ActiveRecord, or explains what this store needs. Called once,
      # when this file is loaded.
      #
      # @param feature [String] what to require
      # @return [void]
      # @raise [LoadError] if ActiveRecord is missing or older than
      #   MINIMUM_ACTIVE_RECORD
      # @api private
      def self.require_active_record(feature = "active_record")
        begin
          require feature
        rescue LoadError
          raise LoadError,
                "#{name} needs the activerecord gem, #{MINIMUM_ACTIVE_RECORD} or later: add it to your Gemfile"
        end
        return if ActiveRecord.gem_version >= Gem::Version.new(MINIMUM_ACTIVE_RECORD)

        raise LoadError, "#{name} needs ActiveRecord #{MINIMUM_ACTIVE_RECORD} or later, got #{ActiveRecord.version}"
      end

      # @param base [Class] ActiveRecord::Base, or an abstract class (e.g.
      #   one with `connects_to`) whose database holds the tables
      # @raise [ArgumentError] if `base` is a concrete model
      def initialize(base: ActiveRecord::Base)
        unless base == ActiveRecord::Base || (base < ActiveRecord::Base && base.abstract_class?)
          raise ArgumentError, "base must be ActiveRecord::Base or an abstract class, got #{base.inspect}"
        end

        @base = base
        @exchanges = model(EXCHANGES_TABLE, "Exchange")
        @summaries = model(SUMMARIES_TABLE, "Summary")
      end

      # @param conversation_id [String]
      # @return [Array<Hash>] the saved messages, oldest first, each with
      #   `"role"`, `"content"`, `"agent"` and `"timestamp"`; `[]` for a
      #   conversation that has none
      # @raise [ArgumentError] if the id isn't valid
      def load(conversation_id)
        column(@exchanges, conversation_id, :messages).flat_map { |json| JSON.parse(json) }
      end

      # Saves `messages` together, as one row.
      #
      # @param conversation_id [String]
      # @param messages [Array<Hash>] each with `role`, `content`, `agent`
      #   and `timestamp`
      # @return [void]
      # @raise [ArgumentError] if the id isn't valid
      def append(conversation_id, messages)
        insert(@exchanges, conversation_id, messages: JSON.generate(messages))
      end

      # @param conversation_id [String]
      # @return [Array<Hash>] the saved summaries, in the order they were
      #   saved, each with `"level"`, `"from"`, `"to"` and `"text"`; `[]` if
      #   there are none
      # @raise [ArgumentError] if the id isn't valid
      def load_summaries(conversation_id)
        column(@summaries, conversation_id, :summary).map { |json| JSON.parse(json) }
      end

      # Saves one finished summary, as one row.
      #
      # @param conversation_id [String]
      # @param summary [Hash] `level`, `from`, `to` and `text`
      # @return [void]
      # @raise [ArgumentError] if the id isn't valid
      def append_summary(conversation_id, summary)
        insert(@summaries, conversation_id, summary: JSON.generate(summary))
      end

      # Removes a conversation and its summaries, in one transaction; does
      # nothing if they don't exist.
      #
      # @param conversation_id [String]
      # @return [void]
      # @raise [ArgumentError] if the id isn't valid
      def delete(conversation_id)
        check(conversation_id)
        with_connection do
          @base.transaction do
            [@exchanges, @summaries].each { |model| model.where(conversation_id: conversation_id).delete_all }
          end
        end
      end

      private

      # A model for `table`, named under this class so ActiveRecord's
      # messages say where it comes from.
      def model(table, kind)
        Class.new(@base) do
          self.table_name = table
          define_singleton_method(:name) { "Chorus::Stores::ActiveRecordStore::#{kind}" }
        end
      end

      def column(model, conversation_id, name)
        check(conversation_id)
        with_connection { model.where(conversation_id: conversation_id).order(:id).pluck(name) }
      end

      def insert(model, conversation_id, attributes)
        check(conversation_id)
        with_connection { model.create!(conversation_id: conversation_id, **attributes) }
        nil
      end

      # ActiveRecord 7.2 and later also give back a connection a query took
      # on its own; 7.1 keeps it until the thread ends.
      def with_connection(&)
        @base.connection_pool.with_connection(&)
      end

      def check(conversation_id)
        return if conversation_id.is_a?(String) && !conversation_id.empty? && conversation_id.size <= MAX_ID_LENGTH

        raise ArgumentError,
              "conversation_id must be a String of 1-#{MAX_ID_LENGTH} characters, got #{conversation_id.inspect}"
      end
    end
  end
end

Chorus::Stores::ActiveRecordStore.require_active_record
