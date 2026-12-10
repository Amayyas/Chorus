# frozen_string_literal: true

# The live smoke test (#136): real, billed calls to the Anthropic API, with
# Chorus's default models and settings, to check what the stubbed specs
# can't: that the API accepts Chorus's requests, and that its responses and
# stream events are what Chorus expects. Run with `rake live`; never part
# of `rake` or CI. Prompts ask for short answers to keep it cheap.
# It tests Chorus as a whole, through several classes, not one of them.
RSpec.describe "Chorus against the real API", :live do # rubocop:disable RSpec/DescribeClass
  let(:events) { [] }
  let(:calls) { [] }

  before do
    Chorus.configure do |config|
      config.on_usage = lambda do |call|
        calls << call
        LiveReport.record(call)
      end
    end
  end

  def say(line) = RSpec.configuration.reporter.message("    #{line}")

  def report(result)
    say "#{result[:agent]}: #{result[:response].tr("\n", ' ')[0, 160]}"
    say "usage: #{result[:usage].to_h.except(:by_model, :calls)}"
  end

  def handle(message, orchestrator: Chorus::Orchestrator.new)
    orchestrator.handle(message) { |event| events << event }.tap { |result| report(result) }
  end

  it "streams an answer through a block, on the default model, whose text joined is the response" do
    result = handle("In one short sentence: why is the sky blue?")

    texts = events.grep(Chorus::Event::Text).map(&:text)
    expect(texts).not_to be_empty
    expect(texts.join).to eq(result[:response])
    expect(result[:usage].calls).to all(have_attributes(model: Chorus::Client::DEFAULT_MODEL, partial: false))
    expect([result[:usage].input_tokens, result[:usage].output_tokens]).to all(be_positive)
  end

  it "searches the web, yielding a search event for each query" do
    result = handle("What's the latest stable Ruby release? Search the web once, then answer in one sentence.")

    searches = events.grep(Chorus::Event::Search)
    expect(result[:agent]).to eq(:web)
    expect(searches).not_to be_empty
    expect(searches).to all(have_attributes(agent: :web, query: a_string_matching(/\S/)))
    expect(result[:usage].web_search_requests).to be_positive
    say "searched for: #{searches.map(&:query).inspect}"
  end

  # The keyword router would send this to the coder, which can't consult
  # itself.
  def research_router = Class.new { def route(_message) = :research }.new

  it "hands off to another agent, yielding a handoff event" do
    result = handle("Explain the Luhn checksum in two sentences. Before you answer, use the ask_agent tool to " \
                    "ask the coder agent for a one-line Ruby method that computes it, and include that line.",
                    orchestrator: Chorus::Orchestrator.new(handoffs: true, router: research_router))

    expect(result[:agent]).to eq(:research)
    expect(result[:handoffs]).not_to be_empty
    expect(events.grep(Chorus::Event::Handoff).map(&:agent)).to eq(result[:handoffs].map { |handoff| handoff[:agent] })
  end

  it "plans a request in steps, yielding each step as it starts and finishes" do
    result = Chorus::Orchestrator.new.plan(
      "In two steps: first explain in one sentence what a palindrome is, then have the coder agent write " \
      "a one-line Ruby method that checks for one."
    ) { |event| events << event }
    report(result)

    steps = events.grep(Chorus::Event::Step)
    expect(result[:steps].size).to be >= 2
    expect(steps.map { |step| [step.number, step.status] })
      .to match_array((1..result[:steps].size).flat_map { |number| [[number, :started], [number, :finished]] })
    expect(events.grep(Chorus::Event::Text).map(&:text).join).to eq(result[:response])
  end

  it "routes a message with the LLM router, on its own model" do
    Chorus.configure { |config| config.router = :llm }

    result = handle("My Ruby method `def add(a, b) = a - b` returns the wrong result. Reply with the fixed line only.")

    expect(result[:agent]).to eq(:coder)
    expect(result[:usage].calls).to include(have_attributes(purpose: :router,
                                                            model: Chorus::LLMRouter::DEFAULT_MODEL))
  end

  it "still reports a response cut short by an exception from the block, as partial" do
    stop = Class.new(StandardError)

    expect do
      Chorus::Orchestrator.new.handle("Count from 1 to 40, one number per line.") do |event|
        raise stop if event.type == :text
      end
    end.to raise_error(stop)

    say "cut short: #{calls.last.to_h}"
    expect(calls.last).to have_attributes(partial: true, input_tokens: be_positive)
  end

  it "summarizes exchanges on the summary model" do
    failures = []
    summary = Chorus::Summarizer.new(on_fallback: ->(error) { failures << error })
                                .summarize(nil, ["User: What's the capital of France?", "research: Paris."])

    say "summary: #{summary.to_s.tr("\n", ' ')[0, 160]}"
    expect(failures).to be_empty
    expect(summary).to match(/\S/)
    expect(calls).to contain_exactly(have_attributes(purpose: :summary, model: Chorus::Summarizer::DEFAULT_MODEL))
  end
end
