# frozen_string_literal: true

# ADR 0021. Chorus::Client#chat's usage specs stream real SSE through the
# SDK; these give the same cases against plain events.
RSpec.describe Chorus::Client::StreamUsage do
  subject(:tally) { described_class.new }

  let(:event) { Struct.new(:type, :message, :usage) }
  let(:usage) do
    Struct.new(:input_tokens, :output_tokens, :cache_creation_input_tokens, :cache_read_input_tokens,
               :server_tool_use, :iterations)
  end
  let(:started) { usage.new(120, 1, 7, 90, nil, nil) }

  def start(model = "claude-opus-5-5")
    event.new(:message_start, Struct.new(:model, :usage).new(model, started))
  end

  def delta(*counts) = event.new(:message_delta, nil, usage.new(*counts))

  describe "#response" do
    it "is nil before message_start, when nothing has been billed" do
      tally.add(delta(nil, 30, nil, nil, nil, nil))

      expect(tally.response).to be_nil
    end

    it "is the model and usage message_start reported" do
      tally.add(start)

      expect(tally.response.model).to eq("claude-opus-5-5")
      expect(tally.response.usage.to_a).to eq([120, 1, 7, 90, nil, nil])
    end

    it "takes each count a message_delta gives, keeping the others" do
      tally.add(start)
      tally.add(delta(nil, 30, nil, 95, :searches, :iterations))

      expect(tally.response.usage.to_a).to eq([120, 30, 7, 95, :searches, :iterations])
    end

    it "ignores every other event" do
      tally.add(start)
      tally.add(event.new(:content_block_stop))

      expect(tally.response.usage.to_a).to eq(started.to_a)
    end

    it "doesn't change the usage message_start reported" do
      tally.add(start)
      tally.add(delta(nil, 30, nil, nil, nil, nil))

      expect(started.output_tokens).to eq(1)
    end
  end
end
