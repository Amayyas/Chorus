# frozen_string_literal: true

RSpec.describe Chorus::Agents::ReviewerAgent do
  let(:client) { instance_double(Chorus::Client) }
  let(:context) { Chorus::Context.new }

  subject(:agent) { described_class.new(client: client) }

  it "is named :reviewer" do
    expect(agent.name).to eq(:reviewer)
  end

  it "has a system prompt that asks for problems first, and no invented ones" do
    expect(agent.system_prompt).to include("most important first").and include("instead of inventing\nproblems")
  end

  it "describes what it handles, for the LLM router" do
    expect(agent.description).to eq(described_class::DESCRIPTION).and include("review")
  end

  it "uses no tools" do
    expect(agent.tools).to be_nil
  end

  describe "#slice_from" do
    def content_of(slice)
      expect(slice.size).to eq(1)
      expect(slice.first[:role]).to eq("user")
      slice.first[:content]
    end

    it "gives the last answer in full, the message it answered, then the request" do
      context.record_turn(user_message: "Sort this list", response: "Use sort_by. #{'x' * 500}", agent: :coder)

      expect(content_of(agent.slice_from(context, "Review that, focusing on speed"))).to eq(
        "<task>\nSort this list\n</task>\n\n" \
        "<answer agent=\"coder\">\nUse sort_by. #{'x' * 500}\n</answer>\n\n" \
        "<request>\nReview that, focusing on speed\n</request>"
      )
    end

    it "skips its own earlier reviews" do
      context.record_turn(user_message: "What is Ruby?", response: "A language", agent: :research)
      context.record_turn(user_message: "Review that", response: "Too short", agent: :reviewer)

      expect(content_of(agent.slice_from(context, "Critique it more harshly"))).to start_with(
        "<task>\nWhat is Ruby?\n</task>\n\n<answer agent=\"research\">\nA language\n</answer>"
      )
    end

    it "leaves out the task when the answer had no user message before it" do
      context.add_message(role: :assistant, content: "Welcome!", agent: :research)

      expect(content_of(agent.slice_from(context, "Review that"))).to eq(
        "<answer agent=\"research\">\nWelcome!\n</answer>\n\n<request>\nReview that\n</request>"
      )
    end

    it "says so when no other agent has answered yet" do
      context.record_turn(user_message: "Review this", response: "Nothing to review", agent: :reviewer)

      expect(content_of(agent.slice_from(context, "Review this: def add(a, b) = a - b"))).to eq(
        "<answer>\n(No agent has answered yet.)\n</answer>\n\n<request>\nReview this: def add(a, b) = a - b\n</request>"
      )
    end
  end

  describe "#call" do
    it "sends the exchange with its own system prompt and no tools" do
      slice = [{ role: "user", content: "<answer agent=\"coder\">...</answer>" }]
      allow(client).to receive(:chat)
        .with(system_prompt: agent.system_prompt, messages: slice, agent: agent.name)
        .and_return("One problem: ...")

      expect(agent.call(slice)).to eq("One problem: ...")
    end
  end
end
