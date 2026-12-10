# frozen_string_literal: true

RSpec.describe Chorus::Usage do
  def usage_call(model: "claude-opus-5-5", purpose: :agent, agent: :coder, **counts)
    zero = described_class::FIELDS.to_h { |field| [field, 0] }
    described_class::Call.new(purpose: purpose, agent: agent, model: model, **zero, **counts)
  end

  let(:opus) do
    usage_call(input_tokens: 1000, output_tokens: 200, cache_read_input_tokens: 800, web_search_requests: 2)
  end
  let(:haiku) do
    usage_call(model: "claude-haiku-5-5", purpose: :router, agent: nil, input_tokens: 300, output_tokens: 10)
  end
  let(:more_opus) { usage_call(input_tokens: 500, output_tokens: 100, cache_creation_input_tokens: 40) }

  describe ".collect" do
    it "returns every call recorded in the block, in order" do
      usage = described_class.collect do
        described_class.record(opus)
        described_class.record(haiku)
      end

      expect(usage.calls).to eq([opus, haiku])
    end

    it "is empty when no call was made" do
      expect(described_class.collect { nil }.calls).to be_empty
    end

    it "closes the scope when the block returns" do
      usage = described_class.collect { nil }
      described_class.record(opus)

      expect(usage.calls).to be_empty
    end

    it "opens a scope at the top level again once one has raised" do
      failing = -> { raise "boom" }
      expect { described_class.collect(&failing) }.to raise_error("boom")

      expect(described_class.collect { nil }.parent).to be_nil
    end

    it "closes the scope when the block raises" do
      outer = described_class.collect do
        failing = -> { raise "boom" }
        expect { described_class.collect(&failing) }.to raise_error("boom")
        described_class.record(opus)
      end

      expect(outer.calls).to eq([opus])
    end
  end

  describe ".record" do
    it "adds the call to the open scope, and to every scope around it" do
      inner = nil
      outer = described_class.collect do
        described_class.record(opus)
        inner = described_class.collect { described_class.record(haiku) }
        described_class.record(more_opus)
      end

      expect(inner.calls).to eq([haiku])
      expect(outer.calls).to eq([opus, haiku, more_opus])
    end

    it "adds calls made in threads started inside the scope" do
      usage = described_class.collect do
        Array.new(4) { Thread.new { 25.times { described_class.record(opus) } } }.each(&:join)
      end

      expect(usage.calls.size).to eq(100)
    end

    it "does nothing outside a scope" do
      expect { described_class.record(opus) }.not_to raise_error
      expect(described_class.collect { nil }.calls).to be_empty
    end
  end

  describe "totals" do
    subject(:usage) do
      described_class.collect { [opus, haiku, more_opus].each { |call| described_class.record(call) } }
    end

    it "sums each count over every call" do
      expect(usage).to have_attributes(input_tokens: 1800, output_tokens: 310, cache_creation_input_tokens: 40,
                                       cache_read_input_tokens: 800, web_search_requests: 2, web_fetch_requests: 0)
    end

    it "gives each model's totals" do
      expect(usage.by_model).to eq(
        "claude-opus-5-5" => { input_tokens: 1500, output_tokens: 300, cache_creation_input_tokens: 40,
                               cache_read_input_tokens: 800, web_search_requests: 2, web_fetch_requests: 0 },
        "claude-haiku-5-5" => { input_tokens: 300, output_tokens: 10, cache_creation_input_tokens: 0,
                                cache_read_input_tokens: 0, web_search_requests: 0, web_fetch_requests: 0 }
      )
    end

    it "turns into plain values, and into JSON" do
      hash = usage.to_h

      expect(hash).to include(input_tokens: 1800, output_tokens: 310, by_model: usage.by_model)
      expect(hash[:calls]).to eq([opus.to_h, haiku.to_h, more_opus.to_h])
      expect(JSON.parse(usage.to_json)).to include("input_tokens" => 1800,
                                                   "calls" => include(include("purpose" => "router",
                                                                              "model" => "claude-haiku-5-5")))
    end

    it "follows the JSON generator's formatting when it's nested in a result" do
      expect(JSON.pretty_generate({ usage: usage })).to include(%(\n    "input_tokens": 1800,\n))
    end

    it "gives its plain values to ActiveSupport's JSON encoding, as Rails' render json: uses" do
      require "active_support"
      require "active_support/json"

      expect(usage.as_json).to eq(usage.to_h)
      expect(JSON.parse({ usage: usage }.to_json)["usage"]).to eq(JSON.parse(usage.to_h.to_json))
      expect(JSON.parse(opus.to_json)).to include("purpose" => "agent", "input_tokens" => 1000)
    end
  end

  # ADR 0021.
  describe "a Call cut short" do
    let(:model_usage) do
      Struct.new(:input_tokens, :output_tokens, :cache_creation_input_tokens, :cache_read_input_tokens,
                 :server_tool_use, :iterations)
    end
    let(:response) { Struct.new(:model, :usage) }

    def answered(model, input) = response.new(model, model_usage.new(input, 5, 0, 0, nil, nil))

    it "isn't partial by default, and says so in its plain values and JSON" do
      expect(opus.partial).to be(false)
      expect(opus.to_h).to include(partial: false)
      expect(JSON.parse(usage_call(partial: true).to_json)).to include("partial" => true)
    end

    it "marks only the models the responses that failed partway through counted for" do
      calls = described_class::Call.from([answered("opus", 10), answered("haiku", 20)],
                                         cut_short: [answered("opus", 30), answered("opus", 5)],
                                         purpose: :agent, agent: :coder)

      expect(calls.map { |call| [call.model, call.input_tokens, call.partial] })
        .to eq([["opus", 45, true], ["haiku", 20, false]])
    end

    it "marks none partial when no response failed" do
      calls = described_class::Call.from([answered("opus", 10)], purpose: :agent, agent: :coder)

      expect(calls.map(&:partial)).to eq([false])
    end

    it "isn't summed into the totals" do
      usage = described_class.collect { described_class.record(usage_call(partial: true, input_tokens: 5)) }

      expect(usage.to_h.except(:by_model, :calls).keys).to eq(described_class::FIELDS)
      expect(usage.by_model.values.first.keys).to eq(described_class::FIELDS)
    end
  end

  it "doesn't let a caller change its calls" do
    usage = described_class.collect { described_class.record(opus) }
    usage.calls << haiku

    expect(usage.calls).to eq([opus])
  end
end
