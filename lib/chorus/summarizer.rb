# frozen_string_literal: true

require_relative "client"
require_relative "errors"

module Chorus
  # Writes the running summary of a conversation with a small, fast model
  # (ADR 0013): given the summary so far and the exchanges recorded since,
  # it returns the updated summary.
  #
  # A failed call never fails a message: `summarize` then returns nil, the
  # slice falls back to its subject lines, and `on_fallback` receives the
  # error.
  #
  # Safe to share across threads: it holds no per-call state.
  class Summarizer
    DEFAULT_MODEL = "claude-haiku-5-5"
    DEFAULT_EFFORT = "low"

    # Fall back to the subject lines quickly rather than hold up the
    # message while the API struggles.
    DEFAULT_MAX_RETRIES = 1
    DEFAULT_TIMEOUT = 30

    # Room for a summary of about 200 words, plus the model's (adaptive)
    # thinking at low effort.
    MAX_TOKENS = 2048

    SYSTEM_PROMPT = <<~PROMPT
      You keep a running summary of a conversation between a user and
      several specialized agents (for example coder, research, web, writer).
      You are given the summary so far, if there is one, and the exchanges
      recorded since. Write the updated summary, in at most about 200 words:
      what the user asked for, what each agent concluded (facts, decisions,
      names of things it built, not full code), and what is still open. Say
      which agent said what. Recent exchanges matter most: shorten older
      points to make room. Write only the summary.
    PROMPT

    # @param client [Chorus::Client, nil] the client for summary calls. By
    #   default, one for DEFAULT_MODEL at DEFAULT_EFFORT, with refusal
    #   fallbacks off (Claude Haiku 5.5 has none), DEFAULT_MAX_RETRIES and
    #   DEFAULT_TIMEOUT; credentials come from Chorus.configuration.
    # @param on_fallback [#call, nil] receives the error each time a summary
    #   call fails (Chorus::APIError or Chorus::ResponseError), e.g. for
    #   logging
    def initialize(client: nil, on_fallback: nil)
      @client = client || default_client
      @on_fallback = on_fallback
    end

    # @param summary [String, nil] the summary so far, or nil for the first
    # @param lines [Array<String>] the new exchanges, one line per message
    #   ("User: ...", "coder: ...")
    # @return [String, nil] the updated summary, or nil if the call failed
    def summarize(summary, lines)
      parts = []
      parts << "<summary_so_far>\n#{summary}\n</summary_so_far>" if summary
      parts << "<new_exchanges>\n#{lines.join("\n\n")}\n</new_exchanges>"
      @client.chat(system_prompt: SYSTEM_PROMPT, messages: [{ role: "user", content: parts.join("\n\n") }],
                   max_tokens: MAX_TOKENS)
    rescue APIError, ResponseError => e
      @on_fallback&.call(e)
      nil
    end

    private

    def default_client
      Client.new(model: DEFAULT_MODEL, effort: DEFAULT_EFFORT, fallbacks: false,
                 max_retries: DEFAULT_MAX_RETRIES, timeout: DEFAULT_TIMEOUT)
    end
  end
end
