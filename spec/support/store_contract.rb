# frozen_string_literal: true

# What stores are given, and how they hand it back.
module StoreSpecHelpers
  def message(content, role: "user", agent: nil)
    { role: role, content: content, agent: agent, timestamp: "2026-12-07T15:02:11.000000Z" }
  end

  def summary = { level: 1, from: 1, to: 10, text: "The user fixed a parser." }

  def stringified(message) = message.transform_keys(&:to_s)
end

# What every store must do (ADR 0008, ADR 0014), whatever it saves to. The
# including group defines `store` and includes StoreSpecHelpers.
RSpec.shared_examples "a Chorus store" do
  include StoreSpecHelpers

  describe "#load" do
    it "returns [] for a conversation that was never saved" do
      expect(store.load("unknown")).to eq([])
    end

    it "returns what was appended, oldest first, with string keys" do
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
  end

  describe "#append" do
    it "never interleaves exchanges from several threads" do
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
    it "returns [] for a conversation with no summaries" do
      store.append("abc", [message("Hello")])

      expect(store.load_summaries("abc")).to eq([])
    end

    it "returns what was appended, in order, with string keys, apart from the messages" do
      merged = { level: 2, from: 1, to: 50, text: "Several fixes." }
      store.append("abc", [message("Hello")])
      store.append_summary("abc", summary)
      store.append_summary("abc", merged)
      store.append_summary("other", summary)

      expect(store.load_summaries("abc")).to eq([stringified(summary), stringified(merged)])
      expect(store.load("abc").size).to eq(1)
    end
  end

  describe "#delete" do
    it "removes a conversation and its summaries, and only that one" do
      store.append("abc", [message("Hello")])
      store.append_summary("abc", summary)
      store.append("other", [message("Kept")])
      store.append_summary("other", summary)
      store.delete("abc")

      expect([store.load("abc"), store.load_summaries("abc")]).to eq([[], []])
      expect([store.load("other").size, store.load_summaries("other").size]).to eq([1, 1])
    end

    it "does nothing for a conversation that doesn't exist" do
      expect { store.delete("unknown") }.not_to raise_error
    end
  end

  it "accepts a UUID as a conversation id" do
    id = "6f1c2e0a-9b3d-4c1e-8f7a-1234567890ab"
    store.append(id, [message("Hi")])

    expect(store.load(id).size).to eq(1)
  end

  it "gives a new Context the history and summaries an earlier one saved" do
    summarizer = Class.new do
      def summarize(*) = "Summary"
      def merge(*) = "Merged"
    end.new
    earlier = Chorus::Context.new(store: store, conversation_id: "abc", summaries: summarizer)
    11.times { |turn| earlier.record_turn(user_message: "Question #{turn}", response: "Answer", agent: :coder) }
    earlier.slice_for(:research, "Next")

    later = Chorus::Context.new(store: store, conversation_id: "abc", summaries: summarizer)
    expect(later.full_history.map(&:content)).to eq(earlier.full_history.map(&:content))
    expect(store.load_summaries("abc").size).to eq(1)
  end
end
