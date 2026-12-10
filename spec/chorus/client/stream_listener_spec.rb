# frozen_string_literal: true

# Chorus::Client#chat's specs stream real SSE through the SDK; these give the
# same cases against plain events, and the ones `chat` can't show.
RSpec.describe Chorus::Client::StreamListener do
  let(:heard) { [] }
  let(:on_text) { ->(text) { heard << [:text, text] } }
  let(:on_search) { ->(query) { heard << [:search, query] } }

  let(:event) { Struct.new(:type, :text, :content_block) }
  let(:block) { Struct.new(:type, :name, :input) }

  def text(value) = event.new(:text, value)

  def stop(input, type: :server_tool_use, name: :web_search)
    event.new(:content_block_stop, nil, block.new(type, name, input))
  end

  def hear(events, **callbacks)
    listener = described_class.for(on_text: nil, on_search: nil, **callbacks)
    events.each { |event| listener.call(event) }
  end

  describe ".for" do
    it "is nil without on_text or on_search" do
      expect(described_class.for(on_text: nil, on_search: nil)).to be_nil
    end

    it "passes each fragment of text to on_text, and each web search's query to on_search, in order" do
      hear([text("Let me "), stop({ query: "luhn" }), text("look.")], on_text: on_text, on_search: on_search)

      expect(heard).to eq([[:text, "Let me "], [:search, "luhn"], [:text, "look."]])
    end

    it "works with on_text alone, skipping searches" do
      hear([text("Hi"), stop({ query: "luhn" })], on_text: on_text)

      expect(heard).to eq([[:text, "Hi"]])
    end

    it "works with on_search alone, skipping text" do
      hear([text("Hi"), stop({ query: "luhn" })], on_search: on_search)

      expect(heard).to eq([[:search, "luhn"]])
    end

    it "returns true when it passed something on, and nil otherwise (ADR 0022)" do
      listener = described_class.for(on_text: on_text, on_search: on_search)
      events = [text("Hi"), stop({ query: "luhn" }), stop({}), event.new(:input_json, nil, nil)]

      expect(events.map { |event| listener.call(event) }).to eq([true, true, nil, nil])
    end

    it "returns nil for what has no callback" do
      expect(described_class.for(on_text: nil, on_search: on_search).call(text("Hi"))).to be_nil
      expect(described_class.for(on_text: on_text, on_search: nil).call(stop({ query: "luhn" }))).to be_nil
    end

    it "skips another server tool, a client tool, other events, and a query that isn't a String" do
      hear([stop({ query: "https://ruby-lang.org" }, name: :web_fetch),
            stop({ query: "ruby" }, type: :tool_use),
            event.new(:input_json, nil, nil),
            stop({}), stop({ query: 42 }), stop("{\"query\":")], on_text: on_text, on_search: on_search)

      expect(heard).to be_empty
    end
  end
end
