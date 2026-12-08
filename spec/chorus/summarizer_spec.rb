# frozen_string_literal: true

RSpec.describe Chorus::Summarizer do
  let(:client) { instance_double(Chorus::Client) }
  let(:failures) { [] }

  subject(:summarizer) { described_class.new(client: client, on_fallback: ->(error) { failures << error }) }

  before { allow(client).to receive(:chat).and_return("The user is fixing a parser; the coder found the bug.") }

  it "returns the updated summary" do
    expect(summarizer.summarize(nil, ["User: Fix my parser", "coder: Fixed it"]))
      .to eq("The user is fixing a parser; the coder found the bug.")
  end

  it "sends the new exchanges, with its own prompt and token limit" do
    summarizer.summarize(nil, ["User: Fix my parser", "coder: Fixed it"])

    content = "<new_exchanges>\nUser: Fix my parser\n\ncoder: Fixed it\n</new_exchanges>"
    expect(client).to have_received(:chat).with(
      system_prompt: described_class::SYSTEM_PROMPT,
      messages: [{ role: "user", content: content }],
      max_tokens: described_class::MAX_TOKENS,
      purpose: :summary
    )
  end

  it "sends the summary so far before the new exchanges" do
    summarizer.summarize("The user asked about Ruby.", ["User: And Python?"])

    content = "<summary_so_far>\nThe user asked about Ruby.\n</summary_so_far>\n\n" \
              "<new_exchanges>\nUser: And Python?\n</new_exchanges>"
    expect(client).to have_received(:chat).with(hash_including(messages: [{ role: "user", content: content }]))
  end

  [Chorus::OverloadedError.new("busy"), Chorus::RefusalError.new(partial_text: "")].each do |error|
    it "returns nil and reports the error when the call fails with #{error.class}" do
      allow(client).to receive(:chat).and_raise(error)

      expect(summarizer.summarize(nil, ["User: Hi"])).to be_nil
      expect(failures).to eq([error])
    end
  end

  describe "#merge" do
    it "sends the summaries, oldest first, with the merge prompt, and returns one summary" do
      expect(summarizer.merge(["Exchanges 1–10: Ruby.", "Exchanges 11–20: Python."]))
        .to eq("The user is fixing a parser; the coder found the bug.")

      content = "<summary>\nExchanges 1–10: Ruby.\n</summary>\n\n<summary>\nExchanges 11–20: Python.\n</summary>"
      expect(client).to have_received(:chat).with(
        system_prompt: described_class::MERGE_PROMPT,
        messages: [{ role: "user", content: content }],
        max_tokens: described_class::MAX_TOKENS,
        purpose: :merge
      )
    end

    it "returns nil and reports the error when the call fails" do
      error = Chorus::OverloadedError.new("busy")
      allow(client).to receive(:chat).and_raise(error)

      expect(summarizer.merge(["Exchanges 1–10: Ruby."])).to be_nil
      expect(failures).to eq([error])
    end
  end

  it "returns nil without a callback too" do
    allow(client).to receive(:chat).and_raise(Chorus::OverloadedError.new("busy"))

    expect(described_class.new(client: client).summarize(nil, ["User: Hi"])).to be_nil
  end

  it "lets other errors through" do
    allow(client).to receive(:chat).and_raise(NoMethodError)

    expect { summarizer.summarize(nil, ["User: Hi"]) }.to raise_error(NoMethodError)
  end

  it "builds its own client for Claude Haiku 5.5, low effort, no refusal fallbacks, 1 retry, 30 s timeout" do
    Chorus.configure { |config| config.api_key = "test-key" }
    allow(Chorus::Client).to receive(:new).and_call_original

    described_class.new

    expect(Chorus::Client).to have_received(:new).with(
      model: "claude-haiku-5-5", effort: "low", fallbacks: false, max_retries: 1, timeout: 30
    )
  end
end
