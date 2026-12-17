# frozen_string_literal: true

RSpec.describe Chorus::Agents::WebSearchAgent do
  let(:client) { instance_double(Chorus::Client) }

  subject(:agent) { described_class.new(client: client) }

  it "is named :web" do
    expect(agent.name).to eq(:web)
  end

  it "has a system prompt that asks it to search and cite its sources" do
    expect(agent.system_prompt).to include("searching the web").and include("URLs of the sources")
  end

  it "describes what it handles, for the LLM router" do
    expect(agent.description).to eq(described_class::DESCRIPTION).and include("current")
  end

  it "declares the server-side web search tool, capped at 5 searches per message" do
    expect(agent.tools).to eq([{ type: "web_search_20260318", name: "web_search", max_uses: 5 }])
  end

  it "accepts a different search cap" do
    expect(described_class.new(client: client, max_searches: 2).tools.first[:max_uses]).to eq(2)
  end

  describe "#call" do
    it "sends its tools along with its system prompt and the context slice" do
      context_slice = [{ role: "user", content: "What's the latest Ruby release?" }]
      allow(client).to receive(:chat)
        .with(system_prompt: agent.system_prompt, messages: context_slice, tools: agent.tools, agent: :web)
        .and_return("Ruby 3.5, released in December. Source: https://www.ruby-lang.org")

      expect(agent.call(context_slice)).to include("Ruby 3.5")
    end
  end

  describe "#call with on_search" do
    it "passes it on to the client, to hear each search (ADR 0020)" do
      context_slice = [{ role: "user", content: "Ruby news?" }]
      on_search = ->(_query) {}
      allow(client).to receive(:chat).and_return("Ruby 3.5 is out.")

      agent.call(context_slice, on_search: on_search)

      expect(client).to have_received(:chat).with(system_prompt: agent.system_prompt, messages: context_slice,
                                                  tools: agent.tools, agent: :web, on_search: on_search)
    end
  end

  describe "#call with on_source" do
    it "passes it on to the client, to hear each cited source (ADR 0023)" do
      context_slice = [{ role: "user", content: "Ruby news?" }]
      on_source = ->(_url, _title) {}
      allow(client).to receive(:chat).and_return("Ruby 3.5 is out.")

      agent.call(context_slice, on_source: on_source)

      expect(client).to have_received(:chat).with(system_prompt: agent.system_prompt, messages: context_slice,
                                                  tools: agent.tools, agent: :web, on_source: on_source)
    end
  end

  describe "#call with extra tools" do
    it "sends them after its own, with the tool handler" do
      context_slice = [{ role: "user", content: "Ruby news?" }]
      ask_agent = { name: "ask_agent" }
      handler = ->(_name, _input) { "answer" }
      allow(client).to receive(:chat).and_return("Ruby 3.5 is out.")

      agent.call(context_slice, extra_tools: [ask_agent], tool_handler: handler)

      expect(client).to have_received(:chat).with(system_prompt: agent.system_prompt, messages: context_slice,
                                                  tools: [*agent.tools, ask_agent], tool_handler: handler,
                                                  agent: :web)
    end
  end
end
