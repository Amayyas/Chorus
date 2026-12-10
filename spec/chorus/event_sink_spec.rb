# frozen_string_literal: true

RSpec.describe Chorus::EventSink do
  let(:events) { [] }
  let(:sink) { described_class.new(->(event) { events << event }) }
  let(:silent) { described_class.new(nil) }

  def text(value) = Chorus::Event::Text.new(text: value)

  # A method that streams "Hel" then "lo" when given on_text.
  def streaming(slice, on_text: nil, tools: nil)
    on_text&.call("Hel")
    on_text&.call("lo")
    "Hello from #{slice} with #{tools.inspect}"
  end

  def plain(slice, tools: nil) = "Hi from #{slice} with #{tools}"

  # A method that searches for "luhn" when given on_search.
  def searching(slice, on_search: nil)
    on_search&.call("luhn")
    "Found #{slice}"
  end

  def search(query, agent) = Chorus::Event::Search.new(query: query, agent: agent)

  describe "#listening?" do
    it "is true with a block, false without" do
      expect([sink.listening?, silent.listening?]).to eq([true, false])
    end
  end

  describe "#call" do
    it "passes the event to the block" do
      sink.call(text("Hi"))

      expect(events).to eq([text("Hi")])
    end

    it "does nothing without a block" do
      expect { silent.call(text("Hi")) }.not_to raise_error
    end

    it "never runs the block twice at once, whatever the threads" do
      running = 0
      most = 0
      sink = described_class.new(lambda do |_event|
        running += 1
        most = [most, running].max
        sleep 0.01
        running -= 1
      end)

      Array.new(4) { Thread.new { sink.call(text("Hi")) } }.each(&:join)

      expect(most).to eq(1)
    end
  end

  describe "#answer" do
    it "streams a method that takes on_text, passing the rest on" do
      expect(sink.answer(method(:streaming), "slice", tools: 1)).to eq("Hello from slice with 1")
      expect(events).to eq([text("Hel"), text("lo")])
    end

    it "streams a method that can't take on_text as one event, once it returns" do
      expect(sink.answer(method(:plain), "slice", tools: 1)).to eq("Hi from slice with 1")
      expect(events).to eq([text("Hi from slice with 1")])
    end

    it "yields nothing for an empty answer from a method that can't take on_text" do
      sink.answer(->(_slice) { "" }, "slice")

      expect(events).to be_empty
    end

    it "passes no on_text when told not to stream" do
      expect(sink.answer(method(:streaming), "slice", stream: false, tools: 1)).to eq("Hello from slice with 1")
      expect(events).to be_empty
    end

    it "passes no on_text without a block, passing the rest on" do
      expect(silent.answer(->(_slice, on_text: nil) { on_text.inspect }, "slice")).to eq("nil")
      expect(silent.answer(method(:streaming), "slice", tools: 1)).to eq("Hello from slice with 1")
    end

    # ADR 0020.
    it "passes the agent's searches on as Search events, its text streamed or not" do
      sink.answer(method(:searching), "a", agent: :web)
      sink.answer(method(:searching), "b", agent: :coder, stream: false)

      expect(events).to eq([search("luhn", :web), text("Found a"), search("luhn", :coder)])
    end

    it "passes no on_search without an agent, without a block, or to a method that can't take it" do
      expect(sink.answer(method(:searching), "a")).to eq("Found a")
      expect(silent.answer(method(:searching), "b", agent: :web)).to eq("Found b")
      expect(sink.answer(method(:plain), "c", agent: :web, stream: false)).to eq("Hi from c with ")
      expect(events).to eq([text("Found a")])
    end
  end

  describe "#step" do
    it "passes a Step event" do
      sink.step({ agent: :coder, task: "B", after: [] }, 2, :started)

      expect(events).to eq([Chorus::Event::Step.new(number: 2, agent: :coder, task: "B", status: :started)])
    end
  end

  describe "#searches_by" do
    it "passes each query on as a Search event by the agent" do
      sink.searches_by(:web).call("luhn")

      expect(events).to eq([search("luhn", :web)])
      expect(events.first.type).to eq(:search)
    end
  end
end
