# frozen_string_literal: true

require_relative "client"
require_relative "context"

module Chorus
  # App-wide defaults for every Chorus::Client and Chorus::Context, set once
  # with `Chorus.configure` (#7). Each setting starts at the built-in default
  # (Client::DEFAULT_MODEL, Context::DEFAULT_MAX_OWN_TURNS, ...).
  #
  # Values are read when a Client or Context is created, and an argument
  # passed to `.new` always wins. Changing a setting later doesn't affect
  # objects that already exist. Values are checked when they're used, so an
  # invalid effort or limit raises ArgumentError from `.new`.
  class Configuration
    # @return [String, nil] Anthropic API key; nil lets the SDK find
    #   credentials itself (ANTHROPIC_API_KEY, `ant auth login`, ...)
    attr_accessor :api_key

    # @return [String] model id, e.g. "claude-opus-5-5"
    attr_accessor :model

    # @return [String, nil] one of Client::EFFORT_LEVELS, or nil to leave it out
    attr_accessor :effort

    # @return [Boolean] whether a declined request may be re-run on another model
    attr_accessor :fallbacks

    # @return [Integer] the most tokens an agent's answer may use, thinking
    #   included (ADR 0019)
    attr_accessor :max_tokens

    # @return [Integer] retries after a retryable failure
    attr_accessor :max_retries

    # @return [Numeric] seconds to wait for each attempt
    attr_accessor :timeout

    # @return [Integer] how many of an agent's own recent turns are replayed verbatim
    attr_accessor :max_own_turns

    # @return [Integer] how many subjects each summary line lists at most
    attr_accessor :max_summary_subjects

    # @return [#load, #append, nil] where conversations are saved, e.g. a
    #   Chorus::Stores::FileStore (ADR 0008); used by a Context created with
    #   a conversation_id. nil keeps history in memory only.
    attr_accessor :store

    # @return [Symbol] which router a default Orchestrator uses: :keyword
    #   (Chorus::Router, no API call) or :llm (Chorus::LLMRouter, see ADR 0006)
    attr_accessor :router

    # @return [Symbol, #summarize] how slices tell an agent about the rest
    #   of the conversation: :subjects (subject lines, no API call), :llm (a
    #   layered summary written by a small model, ADR 0014) or a summarizer
    #   answering `summarize` and `merge`
    attr_accessor :summaries

    # @return [Boolean] whether agents answering through Orchestrator#handle
    #   may consult another agent partway through their answer (ADR 0012)
    attr_accessor :handoffs

    # @return [#call, nil] receives each Chorus::Usage::Call as an API call
    #   ends, e.g. for logging or budgets (ADR 0015); used by every Client
    #   created afterwards, including those LLMRouter and Summarizer build
    attr_accessor :on_usage

    def initialize
      @api_key = nil
      @model = Client::DEFAULT_MODEL
      @effort = Client::DEFAULT_EFFORT
      @fallbacks = true
      @max_tokens = Client::DEFAULT_MAX_TOKENS
      @max_retries = Client::DEFAULT_MAX_RETRIES
      @timeout = Client::DEFAULT_TIMEOUT
      @max_own_turns = Context::DEFAULT_MAX_OWN_TURNS
      @max_summary_subjects = Context::DEFAULT_MAX_SUMMARY_SUBJECTS
      @router = :keyword
      @store = nil
      @handoffs = false
      @summaries = :subjects
      @on_usage = nil
    end
  end

  # The settings in effect.
  # Set at load time rather than lazily, so two threads can't race to create it.
  @configuration = Configuration.new

  class << self
    # @return [Chorus::Configuration] the settings in effect
    attr_reader :configuration

    # Sets app-wide defaults. Call it once at boot, before creating any
    # Client, Orchestrator or Context; it isn't meant to change while other
    # threads are creating them.
    #
    # @example
    #   Chorus.configure do |config|
    #     config.model = "claude-sonnet-5-5"
    #     config.effort = "high"
    #   end
    #
    # @yieldparam config [Chorus::Configuration]
    # @return [Chorus::Configuration]
    def configure
      yield configuration
      configuration
    end

    # Restores every setting to its built-in default (handy in tests).
    #
    # @return [Chorus::Configuration] the fresh configuration
    def reset_configuration!
      @configuration = Configuration.new
    end
  end
end
