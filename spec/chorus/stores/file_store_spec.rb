# frozen_string_literal: true

require "tmpdir"

RSpec.describe Chorus::Stores::FileStore do
  subject(:store) { described_class.new(directory) }

  let(:tmpdir) { Dir.mktmpdir("chorus-store") }
  let(:directory) { File.join(tmpdir, "conversations") }

  after { FileUtils.rm_rf(tmpdir) }

  def message(content, role: "user", agent: nil)
    { role: role, content: content, agent: agent, timestamp: "2026-12-07T15:02:11.000000Z" }
  end

  def stringified(message) = message.transform_keys(&:to_s)

  it "creates its directory" do
    store

    expect(File.directory?(directory)).to be(true)
  end

  describe "#load" do
    it "returns [] for a conversation that was never saved" do
      expect(store.load("unknown")).to eq([])
    end

    it "returns what was appended, oldest first" do
      first = [message("Fix my bug"), message("Fixed", role: "assistant", agent: "coder")]
      second = [message("Thanks")]
      store.append("abc", first)
      store.append("abc", second)

      expect(store.load("abc")).to eq((first + second).map { |saved| stringified(saved) })
    end

    it "keeps conversations apart" do
      store.append("one", [message("For one")])
      store.append("two", [message("For two")])

      expect(store.load("one").map { |saved| saved["content"] }).to eq(["For one"])
    end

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

    it "never interleaves writes from several threads" do
      Array.new(8) do |thread|
        Thread.new do
          25.times { |turn| store.append("shared", [message("q#{thread}-#{turn}"), message("a#{thread}-#{turn}")]) }
        end
      end.each(&:join)

      contents = store.load("shared").map { |saved| saved["content"] }
      pairs = contents.each_slice(2).to_a
      expect(pairs.size).to eq(200)
      expect(pairs).to all(satisfy { |question, answer| answer == question.sub("q", "a") })
    end
  end

  describe "#load_summaries" do
    let(:summary) { { level: 1, from: 1, to: 10, text: "The user fixed a parser." } }

    it "returns [] for a conversation with no summaries" do
      store.append("abc", [message("Hello")])

      expect(store.load_summaries("abc")).to eq([])
    end

    it "returns what was appended, in order, with string keys" do
      merged = { level: 2, from: 1, to: 50, text: "Several fixes." }
      store.append_summary("abc", summary)
      store.append_summary("abc", merged)

      expect(store.load_summaries("abc")).to eq([stringified(summary), stringified(merged)])
    end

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

  describe "#delete" do
    it "removes a conversation and its summaries" do
      store.append("abc", [message("Hello")])
      store.append_summary("abc", { level: 1, from: 1, to: 10, text: "Hi." })
      store.delete("abc")

      expect(store.load("abc")).to eq([])
      expect(store.load_summaries("abc")).to eq([])
    end

    it "does nothing for a conversation that doesn't exist" do
      expect { store.delete("unknown") }.not_to raise_error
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

    it "accepts letters, digits, _ and - (e.g. a UUID)" do
      id = "6f1c2e0a-9b3d-4c1e-8f7a-1234567890ab"
      store.append(id, [message("Hi")])

      expect(store.load(id).size).to eq(1)
    end
  end
end
