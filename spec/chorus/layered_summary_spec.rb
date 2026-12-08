# frozen_string_literal: true

RSpec.describe Chorus::LayeredSummary do
  # Records what it was asked, and answers "summary #N" or "merged #N".
  let(:summarizer) do
    Class.new do
      attr_reader :summarized, :merged

      def initialize
        @summarized = []
        @merged = []
      end

      def summarize(summary, lines)
        @summarized << [summary, lines]
        "summary ##{@summarized.size}"
      end

      def merge(summaries)
        @merged << summaries
        "merged ##{@merged.size}"
      end
    end.new
  end
  let(:saved) { [] }

  subject(:layered) { described_class.new(summarizer, save: ->(summary) { saved << summary }) }

  def exchange(number)
    [Chorus::Context::Message.new(role: :user, content: "question #{number}"),
     Chorus::Context::Message.new(role: :assistant, content: "answer #{number}", agent: :research)]
  end

  def exchanges(count) = Array.new(count) { |index| exchange(index + 1) }

  # Brings the summary up to date one exchange at a time, as a conversation
  # where every message builds a slice would.
  def converse(count) = (1..count).map { |size| layered.text_for(exchanges(size)) }.last

  def entries(text) = text.split("\n\n")

  it "is nil, without a call, when nothing has been said" do
    expect(layered.text_for([])).to be_nil
    expect(summarizer.summarized).to be_empty
  end

  it "summarizes the first exchange with no summary so far, labeled with what it covers" do
    expect(layered.text_for(exchanges(1))).to eq("Exchange 1: summary #1")
    expect(summarizer.summarized).to eq([[nil, ["User: question 1", "research: answer 1"]]])
  end

  it "reuses the summary while no exchange has been recorded since" do
    layered.text_for(exchanges(2))

    expect(layered.text_for(exchanges(2))).to eq("Exchanges 1–2: summary #1")
    expect(layered.text_for(exchanges(1))).to eq("Exchanges 1–2: summary #1")
    expect(summarizer.summarized.size).to eq(1)
  end

  it "folds only the new exchanges into the open block's summary" do
    layered.text_for(exchanges(2))

    expect(layered.text_for(exchanges(3))).to eq("Exchanges 1–3: summary #2")
    expect(summarizer.summarized.last).to eq(["summary #1", ["User: question 3", "research: answer 3"]])
  end

  it "starts from the last #{described_class::REBUILD_TURNS} exchanges when the open block is empty" do
    text = layered.text_for(exchanges(described_class::REBUILD_TURNS + 2))

    summary, lines = summarizer.summarized.first
    expect(summary).to be_nil
    expect(lines.first).to eq("User: question 3")
    expect(lines.size).to eq(described_class::REBUILD_TURNS * 2)
    expect(entries(text)).to eq(["(2 earlier exchanges not summarized)", "Exchanges 3–32: summary #1"])
  end

  it "says so for a single exchange not summarized" do
    expect(layered.text_for(exchanges(described_class::REBUILD_TURNS + 1)))
      .to start_with("(1 earlier exchange not summarized)\n\n")
  end

  it "folds in every new exchange at once when the open block has a summary" do
    layered.text_for(exchanges(1))
    layered.text_for(exchanges(described_class::REBUILD_TURNS + 3))

    _summary, lines = summarizer.summarized.last
    expect(lines.first).to eq("User: question 2")
    expect(lines.size).to eq((described_class::REBUILD_TURNS + 2) * 2)
  end

  describe "sealing" do
    it "seals the open block once it covers #{described_class::BLOCK_SIZE} exchanges, and saves it" do
      expect(converse(9)).to eq("Exchanges 1–9: summary #9")
      expect(saved).to be_empty

      expect(converse(10)).to eq("Exchanges 1–10: summary #10")
      expect(saved).to eq([{ level: 1, from: 1, to: 10, text: "summary #10" }])
    end

    it "starts a new block after it, from no summary" do
      converse(10)

      expect(layered.text_for(exchanges(11))).to eq("Exchanges 1–10: summary #10\n\nExchange 11: summary #11")
      expect(summarizer.summarized.last).to eq([nil, ["User: question 11", "research: answer 11"]])
    end

    it "seals a block that grew past #{described_class::BLOCK_SIZE} in one update" do
      layered.text_for(exchanges(8))
      layered.text_for(exchanges(13))

      expect(saved).to eq([{ level: 1, from: 1, to: 13, text: "summary #2" }])
    end
  end

  describe "merging" do
    it "merges #{described_class::MERGE_COUNT} sealed summaries into one of the next level, and saves it" do
      text = converse(50)

      expect(summarizer.merged).to eq([["Exchanges 1–10: summary #10", "Exchanges 11–20: summary #20",
                                        "Exchanges 21–30: summary #30", "Exchanges 31–40: summary #40",
                                        "Exchanges 41–50: summary #50"]])
      expect(saved.last).to eq({ level: 2, from: 1, to: 50, text: "merged #1" })
      expect(text).to eq("Exchanges 1–50: merged #1")
    end

    it "keeps the summaries in order around a merge" do
      converse(50)

      expect(entries(converse(62))).to eq(["Exchanges 1–50: merged #1", "Exchanges 51–60: summary #60",
                                           "Exchanges 61–62: summary #62"])
    end

    it "keeps the summaries unmerged when the merge fails, and tries again at the next update" do
      allow(summarizer).to receive(:merge).and_return(nil, "merged again")

      expect(entries(converse(50)).size).to eq(5)
      expect(saved.map { |summary| summary[:level] }).to eq([1] * 5)

      expect(entries(converse(51))).to eq(["Exchanges 1–50: merged again", "Exchange 51: summary #51"])
      expect(summarizer).to have_received(:merge).twice
    end

    it "merges the oldest #{described_class::MERGE_COUNT} when more have built up meanwhile" do
      allow(summarizer).to receive(:merge).and_return(*Array.new(10), "merged at last")

      expect(entries(converse(60))).to eq(["Exchanges 1–50: merged at last", "Exchanges 51–60: summary #60"])
    end
  end

  context "without a save callable" do
    subject(:layered) { described_class.new(summarizer) }

    it "seals and merges all the same" do
      expect(converse(50)).to eq("Exchanges 1–50: merged #1")
    end
  end

  # The acceptance test of #19: a long conversation, one message at a time.
  describe "over a long conversation" do
    it "keeps at most #{described_class::MERGE_COUNT - 1} summaries per level, plus the open block's" do
      text = converse(249)

      expect(entries(text)).to eq(
        ["Exchanges 1–50: merged #1", "Exchanges 51–100: merged #2", "Exchanges 101–150: merged #3",
         "Exchanges 151–200: merged #4", "Exchanges 201–210: summary #210", "Exchanges 211–220: summary #220",
         "Exchanges 221–230: summary #230", "Exchanges 231–240: summary #240", "Exchanges 241–249: summary #249"]
      )
    end

    it "merges level after level, with one summary call per message and one merge per full level" do
      text = converse(250)

      expect(text).to eq("Exchanges 1–250: merged #6")
      expect(summarizer.summarized.size).to eq(250)
      expect(summarizer.merged.last).to eq(["Exchanges 1–50: merged #1", "Exchanges 51–100: merged #2",
                                            "Exchanges 101–150: merged #3", "Exchanges 151–200: merged #4",
                                            "Exchanges 201–250: merged #5"])
      expect(saved.group_by { |summary| summary[:level] }.transform_values(&:size)).to eq(1 => 25, 2 => 5, 3 => 1)
    end
  end

  describe "with saved summaries" do
    subject(:layered) { described_class.new(summarizer, saved: saved_summaries) }

    let(:saved_summaries) do
      [{ "level" => 1, "from" => 51, "to" => 60, "text" => "block" },
       { level: 2, from: 1, to: 50, text: "earlier" },
       { "level" => 1, "from" => 1, "to" => 10, "text" => "merged away" },
       { "level" => 1, "from" => 41, "to" => 50, "text" => "merged away too" },
       { level: 1, from: 51, to: 60, text: "block, saved again" }]
    end

    it "starts from them, dropping those another one covers, and summarizes only what follows" do
      expect(entries(layered.text_for(exchanges(62))))
        .to eq(["Exchanges 1–50: earlier", "Exchanges 51–60: block, saved again", "Exchanges 61–62: summary #1"])
      expect(summarizer.summarized).to eq([[nil, ["User: question 61", "research: answer 61",
                                                  "User: question 62", "research: answer 62"]]])
    end

    it "makes no call when they cover every exchange" do
      expect(layered.text_for(exchanges(60))).to eq("Exchanges 1–50: earlier\n\nExchanges 51–60: block, saved again")
      expect(summarizer.summarized).to be_empty
    end
  end

  context "when the summary call fails" do
    before do
      allow(summarizer).to receive(:summarize).and_return("summary #1", nil, "summary #3")
    end

    it "is nil, and keeps what it covered so the next call tries again" do
      layered.text_for(exchanges(1))

      expect(layered.text_for(exchanges(2))).to be_nil
      expect(layered.text_for(exchanges(2))).to eq("Exchanges 1–2: summary #3")
      expect(summarizer).to have_received(:summarize).with("summary #1", ["User: question 2", "research: answer 2"])
                                                     .twice
    end
  end

  context "when saving fails" do
    let(:failing_save) { ->(_summary) { raise Errno::ENOSPC } }

    subject(:layered) { described_class.new(summarizer, save: failing_save) }

    it "lets the error through and doesn't seal the block" do
      layered.text_for(exchanges(9))

      expect { layered.text_for(exchanges(10)) }.to raise_error(Errno::ENOSPC)
      expect(layered.text_for(exchanges(10))).to eq("Exchanges 1–10: summary #2")
    end

    it "lets the error through and doesn't merge" do
      blocks = (0...5).map { |block| { level: 1, from: (block * 10) + 1, to: (block + 1) * 10, text: "block" } }
      layered = described_class.new(summarizer, saved: blocks, save: failing_save)

      expect { layered.text_for(exchanges(51)) }.to raise_error(Errno::ENOSPC)
      expect(entries(layered.text_for(exchanges(51))).size).to eq(6)
    end
  end

  it "makes one call for callers that arrive during an update" do
    started = Queue.new
    release = Queue.new
    slow = Class.new do
      define_method(:summarize) do |_summary, _lines|
        started << true
        release.pop
        "summary"
      end
    end.new
    layered = described_class.new(slow)
    allow(slow).to receive(:summarize).and_call_original

    first = Thread.new { layered.text_for(exchanges(1)) }
    started.pop
    second = Thread.new { layered.text_for(exchanges(1)) }
    Thread.pass until second.status == "sleep"
    release << true

    expect([first.value, second.value]).to eq(["Exchange 1: summary"] * 2)
    expect(slow).to have_received(:summarize).once
  end
end
