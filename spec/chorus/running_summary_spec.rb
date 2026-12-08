# frozen_string_literal: true

RSpec.describe Chorus::RunningSummary do
  # Records what it was asked, and answers "summary #N".
  let(:summarizer) do
    Class.new do
      attr_reader :calls

      def initialize = @calls = []

      def summarize(summary, lines)
        @calls << [summary, lines]
        "summary ##{@calls.size}"
      end
    end.new
  end

  subject(:running) { described_class.new(summarizer) }

  def exchange(number)
    [Chorus::Context::Message.new(role: :user, content: "question #{number}"),
     Chorus::Context::Message.new(role: :assistant, content: "answer #{number}", agent: :research)]
  end

  def exchanges(count) = Array.new(count) { |index| exchange(index + 1) }

  it "is nil, without a call, when nothing has been said" do
    expect(running.text_for([])).to be_nil
    expect(summarizer.calls).to be_empty
  end

  it "summarizes the first exchanges with no summary so far" do
    expect(running.text_for(exchanges(2))).to eq("summary #1")
    expect(summarizer.calls).to eq([[nil, ["User: question 1", "research: answer 1",
                                           "User: question 2", "research: answer 2"]]])
  end

  it "reuses the summary while no exchange has been recorded since" do
    running.text_for(exchanges(2))

    expect(running.text_for(exchanges(2))).to eq("summary #1")
    expect(summarizer.calls.size).to eq(1)
  end

  it "reuses a summary that covers more than it was given" do
    running.text_for(exchanges(3))

    expect(running.text_for(exchanges(2))).to eq("summary #1")
    expect(summarizer.calls.size).to eq(1)
  end

  it "folds only the new exchanges into the summary so far" do
    running.text_for(exchanges(2))

    expect(running.text_for(exchanges(3))).to eq("summary #2")
    expect(summarizer.calls.last).to eq(["summary #1", ["User: question 3", "research: answer 3"]])
  end

  it "starts from the last #{described_class::REBUILD_TURNS} exchanges when there is no summary yet" do
    running.text_for(exchanges(described_class::REBUILD_TURNS + 2))

    summary, lines = summarizer.calls.first
    expect(summary).to be_nil
    expect(lines.first(2)).to eq(["(2 earlier exchanges omitted)", "User: question 3"])
    expect(lines.size).to eq(1 + (described_class::REBUILD_TURNS * 2))
  end

  it "folds in every new exchange at once, even more than #{described_class::REBUILD_TURNS}" do
    running.text_for(exchanges(1))
    running.text_for(exchanges(described_class::REBUILD_TURNS + 3))

    _summary, lines = summarizer.calls.last
    expect(lines.first).to eq("User: question 2")
    expect(lines.size).to eq((described_class::REBUILD_TURNS + 2) * 2)
  end

  context "when the summary call fails" do
    before do
      allow(summarizer).to receive(:summarize).and_return("summary #1", nil, "summary #3")
    end

    it "is nil, and keeps what it covered so the next call tries again" do
      running.text_for(exchanges(1))

      expect(running.text_for(exchanges(2))).to be_nil
      expect(running.text_for(exchanges(2))).to eq("summary #3")
      expect(summarizer).to have_received(:summarize).with("summary #1", ["User: question 2", "research: answer 2"])
                                                     .twice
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
    running = described_class.new(slow)
    allow(slow).to receive(:summarize).and_call_original

    first = Thread.new { running.text_for(exchanges(1)) }
    started.pop
    second = Thread.new { running.text_for(exchanges(1)) }
    Thread.pass until second.status == "sleep"
    release << true

    expect([first.value, second.value]).to eq(%w[summary summary])
    expect(slow).to have_received(:summarize).once
  end
end
