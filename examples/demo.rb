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
end

separator
puts "Plan request: #{PLAN_REQUEST}"
begin
  result = orchestrator.plan(PLAN_REQUEST)
  result[:steps].each_with_index do |step, index|
    puts "Step #{index + 1}, by #{step[:agent]}: #{step[:task]}"
  end
  puts "Answer written by the planner:"
  puts result[:response]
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
rescue Chorus::ResponseError, Chorus::APIError => e
  puts "No answer for this message: #{e.message}"
end

separator
puts "Conversation finished. Full history (#{orchestrator.context.full_history.size} messages) available via orchestrator.context.full_history."
