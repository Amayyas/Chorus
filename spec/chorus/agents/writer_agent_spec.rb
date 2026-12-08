# frozen_string_literal: true

RSpec.describe Chorus::Agents::WriterAgent do
  let(:client) { instance_double(Chorus::Client) }

  subject(:agent) { described_class.new(client: client) }

  it "is named :writer" do
    expect(agent.name).to eq(:writer)
  end

  it "has a system prompt about tone and audience, and no invented details" do
    expect(agent.system_prompt).to include("tone, register and length").and include("placeholder")
  end

  it "describes what it handles, for the LLM router" do
    expect(agent.description).to eq(described_class::DESCRIPTION).and include("prose")
  end

  it "uses no tools" do
    expect(agent.tools).to be_nil
  end

  describe "#call" do
    it "delegates to the client with its own system prompt and the given context slice" do
      context_slice = [{ role: "user", content: "Draft an email announcing the release" }]
      allow(client).to receive(:chat)
        .with(system_prompt: agent.system_prompt, messages: context_slice, agent: agent.name)
        .and_return("Hi team, ...")

      expect(agent.call(context_slice)).to eq("Hi team, ...")
    end
  end
end
