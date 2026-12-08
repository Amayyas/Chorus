#!/usr/bin/env ruby
# frozen_string_literal: true

# Demonstrates the full Chorus flow end-to-end against the real Anthropic API.
#
# Unlike the RSpec suite, this script makes real network calls, so it needs a
# valid ANTHROPIC_API_KEY in the environment:
#
#   ANTHROPIC_API_KEY=sk-ant-... ruby examples/demo.rb

require_relative "../lib/chorus"

MESSAGES = [
  "There's a bug in my Ruby function: it returns nil instead of the sum of an array.",
  "What is the capital of France?",
  "Can you write a function that checks if a string is a palindrome?",
  "Can you explain briefly why the sky is blue?",
  # Routed to the writer, which drafts text ready to send.
  "Draft a short email to my team saying the release moves to next Tuesday.",
  # Routed to the web search agent: searches the web (a few searches, billed
  # per search) and answers with its sources.
  "What's the latest stable Ruby release, and when did it come out?",
  "I'm getting an exception when I call my palindrome function on an empty string — why?",
  # Routed to the reviewer, which reads the previous answer in full.
  "Critique that answer: is the fix complete?",
  # Routed to the memory agent, which reads a transcript of the whole
  # conversation instead of a slice.
  "Can you recall the questions I asked you earlier, apart from the programming ones?"
].freeze

# Sent to Orchestrator#plan rather than handle: the planner splits it into
# steps for several agents, then writes one answer from their results.
PLAN_REQUEST = "Explain how the Luhn checksum works, then write a Ruby method that " \
               "checks a card number with it."

def separator
  puts "-" * 80
end

# What a result's API calls used (ADR 0015): its totals, then each call's
# purpose and agent.
def print_usage(usage)
  calls = usage.calls.map { |call| [call.purpose, call.agent].compact.join(" ") }
  puts "Usage: #{usage.input_tokens} input and #{usage.output_tokens} output tokens, " \
       "over #{calls.size} call(s): #{calls.join(', ')}"
end

# Every API call the demo makes, including those of a message that fails,
# reaches this callback; it's totalled per model at the end. Set before any
# client is created, since clients read it when they're built.
ALL_CALLS = []
Chorus.configure { |config| config.on_usage = ->(call) { ALL_CALLS << call } }

begin
  client = Chorus::Client.new
rescue Chorus::MissingAPIKeyError => e
  warn "Error: #{e.message}"
  exit 1
end

# The default agents, built here so the demo can show what each one is sent:
# most get their slice of the conversation, but the memory and reviewer
# agents build their own view of it (Agent#slice_from).
agents = {
  coder: Chorus::Agents::CoderAgent.new(client: client),
  research: Chorus::Agents::ResearchAgent.new(client: client),
  web: Chorus::Agents::WebSearchAgent.new(client: client),
  memory: Chorus::Agents::MemoryAgent.new(client: client),
  reviewer: Chorus::Agents::ReviewerAgent.new(client: client),
  writer: Chorus::Agents::WriterAgent.new(client: client)
}
orchestrator = Chorus::Orchestrator.new(client: client, agents: agents)

MESSAGES.each_with_index do |message, index|
  separator
  puts "Message ##{index + 1}: #{message}"

  agent_name = Chorus::Router.new.route(message)
  sent = agents.fetch(agent_name).slice_from(orchestrator.context, message)

  puts "Agent chosen by the router: #{agent_name}"
  puts "Context sent: #{sent.size} message(s), #{sent.sum { |turn| turn[:content].size }} characters"

  begin
    result = orchestrator.handle(message)
  rescue Chorus::ResponseError, Chorus::APIError => e
    # Nothing is recorded in the context for a failed turn, so the
    # conversation can carry on with the next message.
    puts "No answer for this message: #{e.message}"
    next
  end

  puts "Agent response:"
  puts result[:response]
  print_usage(result[:usage])
end

separator
puts "Plan request: #{PLAN_REQUEST}"
begin
  result = orchestrator.plan(PLAN_REQUEST)
  # Steps that don't need each other ran at the same time (ADR 0016).
  result[:steps].each_with_index do |step, index|
    needs = step[:after].empty? ? "" : " (after step #{step[:after].join(', ')})"
    puts "Step #{index + 1}, by #{step[:agent]}#{needs}: #{step[:task]}"
  end
  puts "Answer written by the planner:"
  puts result[:response]
  print_usage(result[:usage])
rescue Chorus::PlanningError, Chorus::ResponseError, Chorus::APIError => e
  puts "No answer for this plan: #{e.message}"
end

# With handoffs on, the agent answering can consult another one partway
# through: here the research agent may ask the coder for the snippet.
HANDOFF_REQUEST = "What is a Bloom filter? Show me a small Ruby version."

separator
puts "With handoffs on: #{HANDOFF_REQUEST}"
begin
  result = Chorus::Orchestrator.new(handoffs: true).handle(HANDOFF_REQUEST)
  puts "Answered by #{result[:agent]}, after #{result[:handoffs].size} handoff(s):"
  result[:handoffs].each { |handoff| puts "  asked #{handoff[:agent]}: #{handoff[:task]}" }
  puts result[:response]
  print_usage(result[:usage])
rescue Chorus::ResponseError, Chorus::APIError => e
  puts "No answer for this message: #{e.message}"
end

# With summaries on (ADR 0014), each slice opens with summaries written by
# Claude Haiku 5.5 instead of lists of topics. The conversation above is
# replayed into a context with summaries on, to show what the coder would be
# sent next: only Haiku is called here.
separator
puts "With summaries on"
summary_failures = []
summarizer = Chorus::Summarizer.new(on_fallback: ->(error) { summary_failures << error })
history = orchestrator.context.full_history

# These calls aren't made by handle or plan, so Usage.collect counts them.
summary_usage = Chorus::Usage.collect do
  summarized = Chorus::Context.new(summaries: summarizer)
  history.each { |message| summarized.add_message(role: message.role, content: message.content, agent: message.agent) }
  puts "The coder's next slice opens with:"
  puts summarized.slice_for(:coder, "Now add tests for the palindrome function.").first[:content]

  # In a long conversation, every 5 sealed summaries are merged into one.
  # That starts after 50 exchanges, so here the two halves of the
  # conversation are summarized separately, then merged.
  exchanges = Chorus::Transcript.exchanges(history)
  if exchanges.size >= 2
    first_half, second_half = exchanges.each_slice((exchanges.size / 2.0).ceil).to_a
    halves = [[first_half, 1], [second_half, first_half.size + 1]].map do |half, from|
      text = summarizer.summarize(nil, Chorus::Transcript.lines(half, half.size))
      "Exchanges #{from}–#{from + half.size - 1}: #{text}" if text
    end

    if halves.all?
      merged = summarizer.merge(halves)
      puts "Summaries of each half, merged into one:"
      puts merged if merged
    end
  end
end
summary_failures.each { |error| puts "A summary call failed: #{error.message}" }
print_usage(summary_usage)

separator
puts "Every API call the demo made, by model (through config.on_usage):"
ALL_CALLS.group_by(&:model).each do |model, calls|
  puts "  #{model}: #{calls.size} call(s), #{calls.sum(&:input_tokens)} input and " \
       "#{calls.sum(&:output_tokens)} output tokens, #{calls.sum(&:web_search_requests)} web search(es)"
end

separator
puts "Conversation finished. Full history (#{orchestrator.context.full_history.size} messages) available via orchestrator.context.full_history."
