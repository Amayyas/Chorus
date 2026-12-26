# frozen_string_literal: true

module Chorus
  # Decides which agent should handle a given user message.
  #
  # Keyword matching, with no LLM call (ADR 0002). This is the default
  # router: free, instant and deterministic. Chorus::LLMRouter has the same
  # `route` interface and classifies with a small model instead (ADR 0006).
  class Router
    # Words that, when present in a message, indicate a coding task.
    CODER_KEYWORDS = %w[code bug function error debug script class method variable
                        exception refactor].freeze

    # Words that, when present in a message, signal a need for current
    # information (ADR 0007). Checked after CODER_KEYWORDS, so a message with
    # a coding word still goes to :coder. Only words about *time*: topic
    # words like "weather" or "price" also appear in timeless questions
    # ("weather vs. climate", "price elasticity"); Chorus::LLMRouter can tell
    # those apart.
    WEB_KEYWORDS = %w[latest news today tonight yesterday tomorrow currently recent recently].freeze

    # Words that, when present in a message, point back at the conversation
    # itself (ADR 0009). Checked after CODER_KEYWORDS and before
    # WEB_KEYWORDS: "fix the bug I mentioned earlier" is still a coding task,
    # and "what was the latest thing I asked?" is about the conversation.
    MEMORY_KEYWORDS = %w[remember recall earlier previously forgot forget].freeze

    # Words that, when present in a message, ask for prose written or
    # reworked for a reader. Checked after CODER_KEYWORDS and MEMORY_KEYWORDS
    # and before WEB_KEYWORDS: "draft an email about today's meeting" is a
    # writing task, not a search. "write" itself isn't one of them: "write
    # an explanation of X" is a research question.
    WRITER_KEYWORDS = %w[draft rewrite rephrase proofread email essay article blog newsletter poem story].freeze

    # Words that, when present in a message, ask for a critique of an answer
    # (ADR 0010). Checked first, so "review my code" goes to :reviewer, not
    # :coder. That also catches "a review of the literature on X";
    # Chorus::LLMRouter can tell those apart.
    REVIEW_KEYWORDS = %w[review critique].freeze

    DEFAULT_AGENT = :research
    KEYWORDS = {
      reviewer: REVIEW_KEYWORDS, coder: CODER_KEYWORDS, memory: MEMORY_KEYWORDS,
      writer: WRITER_KEYWORDS, web: WEB_KEYWORDS
    }.freeze

    # @param agents [Hash{Symbol => Object}, nil] registered agents, or nil
    #   for all built-ins. Only the keys matter.
    # @raise [ArgumentError] if the given roster is empty
    def initialize(agents: nil)
      raise ArgumentError, "Router needs at least one agent" if agents && agents.empty?

      @keywords = agents ? KEYWORDS.select { |name, _| agents.key?(name) } : KEYWORDS
      @default_agent = agents && !agents.key?(DEFAULT_AGENT) ? agents.keys.first : DEFAULT_AGENT
    end

    # @param message [String] the raw user message
    # @param previous_agent [Symbol, nil] the agent that answered the last
    #   turn. Accepted for the shared router interface, but not used: a
    #   keyword match says nothing about whether a message is a follow-up.
    # @return [Symbol] the agent name that should handle this message
    #   (by default :research, or the first agent if it is absent)
    def route(message, previous_agent: nil) # rubocop:disable Lint/UnusedMethodArgument
      # Whole words, not substrings: `include?` would match "class" inside
      # "classical" or "news" inside "renews". Matching stays imperfect:
      # "function" is genuinely ambiguous ("a function" vs. "how it
      # functions"); Chorus::LLMRouter exists for that.
      words = message.downcase.scan(/\w+/)
      @keywords.each { |agent, keywords| return agent if keywords.intersect?(words) }
      @default_agent
    end
  end
end
