# frozen_string_literal: true

require "open3"
require "rbconfig"
require "tmpdir"
require "chorus/stores/active_record_store"

# Runs against a SQLite file per example (ADR 0017), or against the
# database CHORUS_TEST_DATABASE_URL names, as CI does for PostgreSQL and
# MySQL (#114). Not DATABASE_URL: ActiveRecord reads that one itself, into
# every connection, the SQLite ones included.
RSpec.describe Chorus::Stores::ActiveRecordStore do
  include StoreSpecHelpers

  subject(:store) { described_class.new }

  let(:tmpdir) { Dir.mktmpdir("chorus-active-record-store") }

  def connect_sqlite(base, name)
    base.establish_connection(adapter: "sqlite3", database: File.join(tmpdir, "#{name}.sqlite3"), pool: 10,
                              timeout: 5000)
  end

  def with_connection(&) = ActiveRecord::Base.connection_pool.with_connection(&)

  # nil when unset or empty, for SQLite
  def database_url = ENV.fetch("CHORUS_TEST_DATABASE_URL", "").then { |url| url unless url.empty? }

  def rows(table, base: ActiveRecord::Base)
    base.connection_pool.with_connection { |connection| connection.select_all("SELECT * FROM #{table}").to_a }
  end

  # Each table's columns and indexes, as the database reports them.
  def schema
    with_connection do |connection|
      %w[chorus_exchanges chorus_summaries].to_h do |table|
        columns = connection.columns(table).map { |column| [column.name, column.sql_type, column.null] }
        indexes = connection.indexes(table).map { |index| [index.name, index.columns, index.unique] }
        [table, [columns, indexes]]
      end
    end
  end

  # A database server outlives the example: put back a table an example
  # dropped, and empty both. Truncated rather than deleted, so PostgreSQL
  # stores new rows in the order they're inserted, as the #load spec needs,
  # rather than in the gaps deleted rows left.
  before do
    if database_url
      ActiveRecord::Base.establish_connection(database_url)
    else
      connect_sqlite(ActiveRecord::Base, "chorus")
    end
    described_class.create_tables
    with_connection do |connection|
      %w[chorus_exchanges chorus_summaries].each { |table| connection.truncate(table) }
    end
  end

  after do
    ActiveRecord::Base.remove_connection
    FileUtils.rm_rf(tmpdir)
  end

  # Included rather than nested, so each example is described by the
  # method it covers ("...#load returns ..."), which mutant selects by.
  include_examples "a Chorus store" # rubocop:disable RSpec/IncludeExamples

  describe "#append" do
    it "saves each call as one row, with the messages as JSON, and when it was saved" do
      returned = store.append("abc", [message("Question"), message("Answer", role: "assistant", agent: "research")])

      expect(returned).to be_nil

      saved = rows("chorus_exchanges")
      expect(saved.size).to eq(1)
      expect(saved.first).to include("conversation_id" => "abc", "created_at" => be_present)
      expect(JSON.parse(saved.first["messages"]).map { |message| message["content"] }).to eq(%w[Question Answer])
    end

    it "is saved in the caller's transaction, and undone with it" do
      ActiveRecord::Base.transaction do
        store.append("abc", [message("Hello")])
        raise ActiveRecord::Rollback
      end

      expect(store.load("abc")).to eq([])
    end
  end

  describe "#load" do
    # Rows are stored 2 then 1. SQLite and MySQL read them through an index
    # in id order whatever the query says, but PostgreSQL can read them in
    # storage order: it's made to here, since which way it picks depends
    # on its statistics. load reuses the connection this thread holds.
    it "returns exchanges in id order, whatever order they were stored in" do
      loaded = with_connection do |connection|
        [2, 1].each do |id|
          messages = connection.quote(JSON.generate([message("Exchange #{id}")]))
          connection.execute("INSERT INTO chorus_exchanges (id, conversation_id, messages, created_at) " \
                             "VALUES (#{id}, 'abc', #{messages}, CURRENT_TIMESTAMP)")
        end
        postgresql = connection.adapter_name == "PostgreSQL"
        connection.execute("SET enable_indexscan = off; SET enable_bitmapscan = off") if postgresql
        store.load("abc")
      ensure
        connection.execute("RESET ALL") if postgresql
      end

      expect(loaded.map { |saved| saved["content"] }).to eq(["Exchange 1", "Exchange 2"])
    end
  end

  describe "#append_summary" do
    it "saves each summary as one row, apart from the messages" do
      store.append_summary("abc", summary)

      expect(rows("chorus_summaries").map { |row| [row["conversation_id"], JSON.parse(row["summary"])] })
        .to eq([["abc", stringified(summary)]])
      expect(rows("chorus_exchanges")).to be_empty
    end
  end

  describe "connections" do
    # What a thread still holds after each call, as a plan step's thread
    # would (ADR 0016).
    def held_after(calls)
      Thread.new do
        calls.map do |call|
          call.call
          ActiveRecord::Base.connection_pool.active_connection?.present?
        end
      end.value
    end

    it "gives back the connection each call took in a thread" do
      calls = [-> { store.append("abc", [message("Hello")]) }, -> { store.load("abc") },
               -> { store.append_summary("abc", summary) }, -> { store.load_summaries("abc") },
               -> { store.delete("abc") }, -> { described_class.create_tables }]

      expect(held_after(calls)).to eq([false] * calls.size)
    end

    it "uses the connection a thread already holds, and leaves it held" do
      held = Thread.new do
        pool = ActiveRecord::Base.connection_pool
        pool.respond_to?(:lease_connection) ? pool.lease_connection : pool.connection # 7.1 has no lease_connection
        store.load("abc")
        ActiveRecord::Base.connection_pool.active_connection?.present?
      ensure
        ActiveRecord::Base.connection_pool.release_connection
      end.value

      expect(held).to be(true)
    end
  end

  describe "#delete" do
    it "rejects an invalid conversation id" do
      expect { store.delete("") }.to raise_error(ArgumentError, /conversation_id must be/)
    end

    it "removes nothing when it can't remove everything" do
      store.append("abc", [message("Hello")])
      with_connection { |connection| connection.drop_table(:chorus_summaries) }

      expect { store.delete("abc") }.to raise_error(ActiveRecord::StatementInvalid)
      expect(store.load("abc").size).to eq(1)
    end
  end

  describe "conversation ids" do
    ["", "x" * 256, nil, 42, :abc].each do |bad_id|
      it "rejects #{bad_id.inspect.slice(0, 20)}" do
        expect { store.load(bad_id) }
          .to raise_error(ArgumentError, "conversation_id must be a String of 1-255 characters, got #{bad_id.inspect}")
        expect { store.append(bad_id, [message("Hi")]) }.to raise_error(ArgumentError)
        expect { store.delete(bad_id) }.to raise_error(ArgumentError)
        expect { store.load_summaries(bad_id) }.to raise_error(ArgumentError)
        expect { store.append_summary(bad_id, summary) }.to raise_error(ArgumentError)
      end
    end

    it "accepts any characters, up to 255 of them" do
      ["user 42/chat #1", "x" * 255].each { |id| store.append(id, [message("Hi")]) }

      expect([store.load("user 42/chat #1").size, store.load("x" * 255).size]).to eq([1, 1])
    end
  end

  describe "base:" do
    it "keeps the tables in the database of the abstract class it's given" do
      secondary = stub_const("ChorusSecondaryRecord", Class.new(ActiveRecord::Base) { self.abstract_class = true })
      connect_sqlite(secondary, "secondary")
      described_class.create_tables(base: secondary)

      described_class.new(base: secondary).append("abc", [message("Elsewhere")])

      expect(rows("chorus_exchanges", base: secondary).size).to eq(1)
      expect(rows("chorus_exchanges")).to be_empty
    ensure
      secondary&.remove_connection
    end

    it "names its models after itself, on the base it was given" do
      models = %i[@exchanges @summaries].map { |model| store.instance_variable_get(model) }

      expect(models.map(&:name)).to eq(%w[Chorus::Stores::ActiveRecordStore::Exchange
                                          Chorus::Stores::ActiveRecordStore::Summary])
      expect(models.map(&:superclass)).to eq([ActiveRecord::Base, ActiveRecord::Base])
    end

    it "rejects a class that isn't abstract" do
      model = stub_const("ChorusConversation", Class.new(ActiveRecord::Base))

      [model, String].each do |base|
        expect { described_class.new(base: base) }
          .to raise_error(ArgumentError, "base must be ActiveRecord::Base or an abstract class, got #{base.inspect}")
      end
    end
  end

  describe ".create_tables" do
    it "does nothing when the tables exist" do
      store.append("abc", [message("Hello")])
      described_class.create_tables

      expect(store.load("abc").size).to eq(1)
    end

    it "creates the same tables as the README's migration" do
      created = schema
      with_connection do |connection|
        %i[chorus_exchanges chorus_summaries].each { |table| connection.drop_table(table) }
      end

      readme = File.read(File.expand_path("../../../README.md", __dir__))
      # The README tells apps to use their own version in Migration[...].
      migration = readme[/^```ruby\n(class CreateChorusTables.*?)^```/m, 1]
                  .sub(/Migration\[[\d.]+\]/, "Migration[#{ActiveRecord::Migration.current_version}]")
      line = readme.lines.index { |text| text.start_with?("class CreateChorusTables") } + 1
      holder = Module.new
      holder.module_eval(migration, "README.md", line)
      ActiveRecord::Migration.suppress_messages { holder::CreateChorusTables.new.migrate(:up) }

      expect(schema).to eq(created)
    end
  end

  describe ".require_active_record" do
    it "explains that the gem is missing" do
      expect { described_class.require_active_record("chorus/no_such_library") }.to raise_error(
        LoadError, "Chorus::Stores::ActiveRecordStore needs the activerecord gem, 7.1 or later: add it to your Gemfile"
      )
    end

    it "explains that ActiveRecord is too old" do
      allow(ActiveRecord).to receive_messages(gem_version: Gem::Version.new("7.0.8"), version: Gem::Version.new("7.0.8"))

      expect { described_class.require_active_record("json") }.to raise_error(
        LoadError, "Chorus::Stores::ActiveRecordStore needs ActiveRecord 7.1 or later, got 7.0.8"
      )
    end

    it "accepts the ActiveRecord installed" do
      expect { described_class.require_active_record("json") }.not_to raise_error
    end

    it "accepts ActiveRecord 7.1" do
      allow(ActiveRecord).to receive(:gem_version).and_return(Gem::Version.new("7.1.0"))

      expect { described_class.require_active_record("json") }.not_to raise_error
    end
  end

  it "isn't loaded by require \"chorus\"" do
    output, status = Open3.capture2(RbConfig.ruby, "-Ilib", "-e",
                                    'require "chorus"; print defined?(ActiveRecord).inspect')

    expect([output, status.success?]).to eq(["nil", true])
  end
end
