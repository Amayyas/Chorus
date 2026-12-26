# frozen_string_literal: true

RSpec.describe Chorus::Router do
  subject(:router) { described_class.new }

  # message => expected agent
  cases = {
    "There's a bug in my sorting function" => :coder,
    "Can you help me debug this Ruby script?" => :coder,
    "Write a function that reverses a string" => :coder,
    "I'm getting an exception when I run my code" => :coder,
    "What is the capital of France?" => :research,
    "Can you explain how photosynthesis works?" => :research,
    "Summarize the history of the Roman Empire" => :research,
    "What's the difference between weather and climate?" => :research,
    "What's the latest news on the Mars mission?" => :web,
    "Who won the match yesterday?" => :web,
    "Is the museum open today?" => :web,
    "What are recently released Ruby gems?" => :web,
    # A coding word wins over a time word, so :coder routing is unchanged.
    "Fix the bug in today's build script" => :coder,
    "What did I ask you earlier?" => :memory,
    "Do you remember my favourite colour?" => :memory,
    "Please recall what we decided" => :memory,
    # A coding word wins over a memory word; a memory word over a time word.
    "Fix the bug I mentioned earlier" => :coder,
    "What was the latest thing I asked you to remember?" => :memory,
    "Review that answer" => :reviewer,
    "Critique your answer, focusing on performance" => :reviewer,
    # A review word wins over every other word, coding words included.
    "Review my code for bugs" => :reviewer,
    "Can you review what you said earlier?" => :reviewer,
    "Draft a short email to my landlord about the broken heater" => :writer,
    "Can you rephrase this paragraph so it sounds friendlier?" => :writer,
    "Write a poem about autumn" => :writer,
    # A writing word wins over a time word; coding and memory words win over it.
    "Draft today's newsletter for our customers" => :writer,
    "Write a function that emails the report" => :coder,
    "Rewrite the email I mentioned earlier" => :memory,
    # "write" alone isn't a writing word: this is a research question.
    "Write an explanation of how vaccines work" => :research,
    # Whole words only: these don't ask for a critique.
    "What did the reviewers decide?" => :research,
    # Topic words alone don't mean "current": these stay with :research.
    "What is price elasticity?" => :research,
    "How do weather forecasts work?" => :research
  }

  cases.each do |message, expected_agent|
    it "routes #{message.inspect} to #{expected_agent.inspect}" do
      expect(router.route(message)).to eq(expected_agent)
    end
  end

  it "keeps keyword priority and defaults to the first registered agent without research" do
    limited = described_class.new(agents: { helper: "General", web: "Search", coder: "Code" })

    expect(limited.route("Review today's code")).to eq(:coder)
    expect(limited.route("Draft an email")).to eq(:helper)
  end

  it "rejects an empty roster" do
    expect { described_class.new(agents: {}) }.to raise_error(ArgumentError, /at least one agent/)
  end

  it "accepts the previous agent but routes on the message alone" do
    expect(router.route("What is the capital of France?", previous_agent: :coder)).to eq(:research)
  end

  it "is case-insensitive when matching keywords" do
    expect(router.route("THERE IS A BUG HERE")).to eq(:coder)
  end

  # Regression cases for a substring-matching bug: a naive `include?` check
  # against the raw message matched "class" inside "classical"/"classic" and
  # "error" inside "errors", misrouting these to :coder.
  describe "whole-word matching (regression)" do
    cases = {
      "What is the classical explanation for gravity?" => :research,
      "Can you summarize this classic novel?" => :research,
      "What errors did historians identify in this account?" => :research
    }

    cases.each do |message, expected_agent|
      it "does not misroute #{message.inspect} on a keyword substring" do
        expect(router.route(message)).to eq(expected_agent)
      end
    end

    it "documents a known residual limitation: standalone ambiguous keywords still misroute" do
      # "function" is a whole word here, not a substring match, but it's
      # inherently ambiguous ("a function" vs. "how it functions"). Keyword
      # matching can't disambiguate that — only a semantic/LLM-based router
      # can. This spec exists so the behavior is a documented, intentional
      # limitation rather than a silent surprise.
      expect(router.route("How does a democracy function in practice?")).to eq(:coder)
    end
  end
end
