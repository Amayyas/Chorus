# frozen_string_literal: true

require "tmpdir"

RSpec.describe Chorus::Stores::FileStore do
  include StoreSpecHelpers

  subject(:store) { described_class.new(directory) }

  let(:tmpdir) { Dir.mktmpdir("chorus-store") }
  let(:directory) { File.join(tmpdir, "conversations") }

  after { FileUtils.rm_rf(tmpdir) }

  # Included rather than nested, so each example is described by the
  # method it covers ("...#load returns ..."), which mutant selects by.
  include_examples "a Chorus store" # rubocop:disable RSpec/IncludeExamples

  it "creates its directory" do
    store

    expect(File.directory?(directory)).to be(true)
  end

  describe "#load" do
    it "ignores a final line cut short by a crash" do
      store.append("abc", [message("Saved")])
      File.write(File.join(directory, "abc.jsonl"), '{"messages":[{"role":"us', mode: "a")

      expect(store.load("abc").map { |saved| saved["content"] }).to eq(["Saved"])
    end
  end

  describe "#append" do
    it "writes each call as one JSON line" do
      store.append("abc", [message("Question"), message("Answer", role: "assistant", agent: "research")])

      lines = File.readlines(File.join(directory, "abc.jsonl"))
      expect(lines.size).to eq(1)
      expect(JSON.parse(lines.first)["messages"].map { |saved| saved["content"] }).to eq(%w[Question Answer])
    end
  end

  describe "#load_summaries" do
    it "ignores a final line cut short by a crash" do
      store.append_summary("abc", summary)
      File.write(File.join(directory, "abc.summaries.jsonl"), '{"level":2,"fr', mode: "a")

      expect(store.load_summaries("abc")).to eq([stringified(summary)])
    end
  end

  describe "#append_summary" do
    it "writes each summary as one JSON line, apart from the messages" do
      store.append("abc", [message("Hello")])
      store.append_summary("abc", { level: 1, from: 1, to: 10, text: "Hi." })

      lines = File.readlines(File.join(directory, "abc.summaries.jsonl"))
      expect(lines.map { |line| JSON.parse(line) }).to eq([{ "level" => 1, "from" => 1, "to" => 10, "text" => "Hi." }])
      expect(store.load("abc").size).to eq(1)
    end
  end

  describe "conversation ids" do
    ["../escape", "a/b", "", "x" * 129, "has space", nil, 42].each do |bad_id|
      it "rejects #{bad_id.inspect}" do
        expect { store.load(bad_id) }.to raise_error(ArgumentError, /conversation_id must be/)
        expect { store.append(bad_id, [message("Hi")]) }.to raise_error(ArgumentError)
        expect { store.delete(bad_id) }.to raise_error(ArgumentError)
        expect { store.load_summaries(bad_id) }.to raise_error(ArgumentError)
        expect { store.append_summary(bad_id, {}) }.to raise_error(ArgumentError)
      end
    end
  end
end
