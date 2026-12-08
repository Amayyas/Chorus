# frozen_string_literal: true

RSpec.describe Chorus::Agents::MemoryAgent do
  let(:client) { instance_double(Chorus::Client) }

  subject(:agent) { described_class.new(client: client) }

  it "is named :memory" do
    expect(agent.name).to eq(:memory)
  end

  it "has a system prompt that keeps it to the transcript" do
    expect(agent.system_prompt).to include("conversation so far").and include("Answer\nonly from the transcript")
  end

  it "describes what it handles, for the LLM router" do
    expect(agent.description).to eq(described_class::DESCRIPTION).and include("conversation")
  end

  it "uses no tools" do
    expect(agent.tools).to be_nil
  end

  it "shows the last 30 exchanges by default" do
    expect(agent.max_turns).to eq(30)
  end

  it "rejects a max_turns that isn't a positive Integer" do
    [0, -1, 2.5, nil].each do |bad|
      expect { described_class.new(client: client, max_turns: bad) }
        .to raise_error(ArgumentError, "max_turns must be an Integer >= 1, got #{bad.inspect}")
    end
  end

  describe "#slice_from" do
    it "asks the context for a transcript capped at its max_turns" do
      context = instance_double(Chorus::Context)
      allow(context).to receive(:transcript_for).and_return([{ role: "user", content: "transcript" }])

      slice = described_class.new(client: client, max_turns: 4).slice_from(context, "What did I ask?")

      expect(slice).to eq([{ role: "user", content: "transcript" }])
      expect(context).to have_received(:transcript_for).with("What did I ask?", max_turns: 4)
    end
  end

  describe "#call" do
    it "sends the transcript with its own system prompt and no tools" do
      transcript = [{ role: "user", content: "<transcript>...</transcript>" }]
      allow(client).to receive(:chat)
        .with(system_prompt: agent.system_prompt, messages: transcript, agent: agent.name)
        .and_return("You asked about the parser.")

      expect(agent.call(transcript)).to eq("You asked about the parser.")
    end
  end
end
