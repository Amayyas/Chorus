# frozen_string_literal: true

require_relative "stores/message_format"
require_relative "transcript"
require_relative "layered_summary"
require_relative "summarizer"

module Chorus
  # Represents the full shared state of a conversation, and knows how to carve
  # out the slice of it that is relevant to a given agent and task.
  #
  # This class is the heart of Chorus's concept: instead of replaying the
  # entire conversation to every agent, `slice_for` builds a small, targeted
  # view of the context. See the comments inside `slice_for` for the exact
  # rules, and docs/adr/0001 and 0003 for why they are what they are. By
  # default no LLM call is involved; with summaries on (ADR 0014), a small
  # model keeps a layered summary of the conversation for the slices.
  #
  # Safe to share across threads (ADR 0005): every read and write of the log
  # holds one lock, and `record_turn` saves a question and its reply as an
  # adjacent pair in one step, so concurrent callers can never interleave
  # them. Concurrent turns are not ordered, though: each is recorded when it
  # completes, and a slice only sees turns recorded before it was built.
  #
  # With a store and a conversation id (ADR 0008), the history is loaded
  # from the store once, when the context is created, and every new message
  # is saved through it as it's recorded. Without them, history lives only
  # in this object's memory. With summaries on and a store that saves
  # summaries too, the finished summaries are loaded and saved the same way.
  class Context
    Message = Struct.new(:role, :content, :agent, :timestamp, keyword_init: true)

    # How many characters of a task we keep when summarizing activity as a
    # subject line. Kept short on purpose — it's a pointer, not a transcript.
    SUBJECT_LENGTH = 60

    # Default for `max_own_turns`: how many of an agent's own most recent
    # (task, response) pairs are replayed verbatim.
    DEFAULT_MAX_OWN_TURNS = 5

    # Default for `max_summary_subjects`: how many subjects a summary line
    # keeps before older ones are counted instead of listed.
    DEFAULT_MAX_SUMMARY_SUBJECTS = 10

    # @return [Integer] how many of an agent's own recent turns are replayed verbatim
    attr_reader :max_own_turns

    # @return [Integer] how many subjects each summary line lists at most
    attr_reader :max_summary_subjects

    # @return [String, nil] the id this conversation is saved under, or nil
    #   if it isn't saved
    attr_reader :conversation_id

    # Every argument but `conversation_id` defaults to the matching
    # `Chorus.configuration` setting (see Chorus.configure), read when the
    # context is created.
    #
    # @param max_own_turns [Integer] how many of an agent's own most recent
    #   (task, response) pairs to replay verbatim (0 or more). Older ones are
    #   folded into a one-line summary of their subjects.
    # @param max_summary_subjects [Integer] how many subjects each summary
    #   line lists (1 or more); older subjects are counted, not listed.
    # @param store [#load, #append, nil] where conversations are saved, e.g.
    #   a Chorus::Stores::FileStore. Only used with a `conversation_id`.
    # @param conversation_id [String, nil] the conversation to load and save
    #   to; nil keeps the history in memory only
    # @param summaries [Symbol, #summarize] how a slice tells an agent about
    #   the rest of the conversation: :subjects (subject lines, no API call),
    #   :llm (a layered summary written by a default Chorus::Summarizer,
    #   ADR 0014), or your own summarizer, answering `summarize` and
    #   `merge`, e.g. `Chorus::Summarizer.new(on_fallback: ...)`. A store
    #   that answers `load_summaries` and `append_summary` keeps the
    #   finished summaries too.
    # @raise [ArgumentError] if either limit is not an Integer in range, if
    #   `conversation_id` is given without a store, or if `summaries` is
    #   none of the above
    def initialize(max_own_turns: Chorus.configuration.max_own_turns,
                   max_summary_subjects: Chorus.configuration.max_summary_subjects,
                   store: Chorus.configuration.store, conversation_id: nil,
                   summaries: Chorus.configuration.summaries)
      @max_own_turns = validate_limit(:max_own_turns, max_own_turns, minimum: 0)
      @max_summary_subjects = validate_limit(:max_summary_subjects, max_summary_subjects, minimum: 1)
      summarizer = summarizer_for(summaries)
      @lock = Mutex.new
      @conversation_id = conversation_id
      @store = store_for(store, conversation_id)
      @messages = @store ? @store.load(conversation_id).map { |saved| Stores::MessageFormat.load(saved) } : []
      @layered_summary = layered_summary_for(summarizer)
    end

    # Records one exchange: the user's message and the agent's reply, appended
    # together as an adjacent pair. Pairs are rebuilt by position (a reply
    # belongs to the user message right before it), so this is the way to
    # record a turn when other threads may be recording too.
    #
    # @param user_message [String] what the user asked
    # @param response [String] the agent's reply
    # @param agent [Symbol] the agent that replied, e.g. :coder
    # @return [void]
    # @raise if the store fails to save it; nothing is recorded then
    def record_turn(user_message:, response:, agent:)
      timestamp = Time.now
      record(
        Message.new(role: :user, content: user_message, agent: nil, timestamp: timestamp),
        Message.new(role: :assistant, content: response, agent: agent, timestamp: timestamp)
      )
    end

    # Appends a single message. Safe to call from several threads, but two
    # calls are not atomic as a pair: to record a question and its reply,
    # use `record_turn`, or another thread's message can land between them.
    #
    # @param role [Symbol] :user or :assistant
    # @param content [String] the message text
    # @param agent [Symbol, nil] which agent produced this message (nil for user messages)
    # @return [void]
    # @raise if the store fails to save it; nothing is recorded then
    def add_message(role:, content:, agent: nil)
      record(Message.new(role: role, content: content, agent: agent, timestamp: Time.now))
    end

    # @return [Symbol, nil] the agent that answered the most recent recorded
    #   turn, or nil if no agent has answered yet. Routers use it to keep a
    #   follow-up ("now add tests for it") with the agent it follows up on.
    def last_agent
      @lock.synchronize { @messages.reverse_each.find { |message| message.role == :assistant && message.agent }&.agent }
    end

    # @return [Array<Message>] the complete, unfiltered history — for debugging/logging only.
    def full_history
      @lock.synchronize { @messages.dup }
    end

    # Builds the context slice for `agent_name` working on `task`.
    #
    # The slice contains, in order:
    #   1. A one-line summary of what OTHER agents have been doing, so this
    #      agent has situational awareness without the full transcript of
    #      their conversations. Built by concatenating short subjects
    #      (truncated prior task text). Omitted if no other agent has spoken.
    #   2. A one-line summary of this agent's own OLDER turns — the ones past
    #      `max_own_turns` — so it knows what it worked on earlier without
    #      their full text. Omitted if there are none.
    #   3. This agent's own `max_own_turns` most recent (task, response)
    #      pairs, verbatim — continuity of memory per role.
    #   4. The current task, which is always the final entry.
    #
    # Each summary line lists at most `max_summary_subjects` subjects, so the
    # whole slice stays bounded however long the conversation runs (#4).
    #
    # With summaries on (ADR 0014), parts 1 and 2 are replaced by one
    # "[Conversation so far]" message holding the layered summary, brought
    # up to date first (small API calls, made outside the lock: usually
    # one, sometimes a merge too). If bringing it up to date fails, the
    # slice falls back to parts 1 and 2.
    #
    # The Anthropic API only requires the conversation to start with a `user`
    # turn; consecutive same-role turns are merged server-side, so we don't
    # need to strictly alternate roles here.
    #
    # Every `content` is a plain String. Keep it that way: since API version
    # 2026-10-21, a `text` block with `citations` in a `user` turn is a 400,
    # so forwarding one agent's raw response blocks into another's input
    # (e.g. for explicit handoff, #17) would need the citations stripped.
    #
    # @param agent_name [Symbol] the agent about to handle `task`, e.g. :coder
    # @param task [String] the current user message
    # @return [Array<Hash>] messages shaped as `{role:, content:}`, ready for `Chorus::Client#chat`
    def slice_for(agent_name, task)
      summary = conversation_summary
      @lock.synchronize { build_slice(agent_name, task, summary) }
    end

    # The memory agent's view (ADR 0009): instead of a slice, a readable
    # transcript of the last `max_turns` exchanges in full (each a user
    # message and whatever was recorded after it), older ones only counted,
    # then the question. Sent as one user message, so every line keeps its
    # speaker and no agent's answer reads as the memory agent's own.
    #
    # @param task [String] the user's question
    # @param max_turns [Integer] exchanges shown in full
    # @return [Array<Hash>] one `{role: "user", content:}` message
    def transcript_for(task, max_turns:)
      exchanges = @lock.synchronize { Transcript.exchanges(@messages) }
      transcript = Transcript.lines(exchanges, max_turns).join("\n\n")

      [{ role: "user", content: "<transcript>\n#{transcript}\n</transcript>\n\n<question>\n#{task}\n</question>" }]
    end

    # The reviewer's view (ADR 0010): the latest answer recorded by an agent
    # not in `excluding`, in full, with the user message it answered.
    # Assistant messages recorded without an agent are skipped, as in
    # #last_agent.
    #
    # @param excluding [Array<Symbol>] agents whose answers to skip, e.g. the
    #   reviewer's own
    # @return [Hash, nil] `{task:, agent:, response:}`, where `task` is nil if
    #   the answer wasn't preceded by a user message; nil if there is no such
    #   answer
    def last_exchange(excluding: [])
      @lock.synchronize do
        index = @messages.rindex do |message|
          message.role == :assistant && message.agent && !excluding.include?(message.agent)
        end
        exchange_ending_at(index) if index
      end
    end

    private

    # The layered summary, up to date with every exchange recorded so far,
    # or nil when summaries are off, nothing has been said, or the summary
    # call failed. Called outside the lock: it may make API calls.
    def conversation_summary
      return unless @layered_summary

      @layered_summary.text_for(@lock.synchronize { Transcript.exchanges(@messages) })
    end

    def summarizer_for(summaries)
      case summaries
      when :subjects then nil
      when :llm then Summarizer.new
      else
        return summaries if summaries.respond_to?(:summarize) && summaries.respond_to?(:merge)

        raise ArgumentError,
              "summaries must be :subjects, :llm or a summarizer (with summarize and merge), got #{summaries.inspect}"
      end
    end

    # Loads and saves the finished summaries through the store when it
    # can (ADR 0014); otherwise they're kept in memory only.
    def layered_summary_for(summarizer)
      return unless summarizer
      return LayeredSummary.new(summarizer) unless saves_summaries?

      LayeredSummary.new(summarizer, saved: @store.load_summaries(@conversation_id),
                                     save: ->(summary) { @store.append_summary(@conversation_id, summary) })
    end

    def saves_summaries?
      @store.respond_to?(:load_summaries) && @store.respond_to?(:append_summary)
    end

    # Saves `messages` (one `append`, so all or none) and only then adds them
    # to the in-memory history, all under the lock: a failed save records
    # nothing anywhere, and saved order matches memory order.
    def record(*messages)
      @lock.synchronize do
        @store&.append(@conversation_id, messages.map { |message| Stores::MessageFormat.dump(message) })
        @messages.concat(messages)
      end
    end

    def store_for(store, conversation_id)
      return nil unless conversation_id
      return store if store

      raise ArgumentError, "conversation_id needs a store: set Chorus.configuration.store or pass store:"
    end

    # The body of `slice_for`, run while holding the lock: every helper below
    # reads @messages, and they must all see the same log.
    def build_slice(agent_name, task, summary)
      slice = []

      if summary
        slice << { role: "user", content: "[Conversation so far]\n#{summary}" }
      else
        others = other_agents_summary(agent_name)
        slice << { role: "user", content: "[Other agents' context] #{others}" } if others
      end

      slice.concat(own_history_for(agent_name, earlier_work: summary.nil?))

      slice << { role: "user", content: task }
      slice
    end

    # This agent's own past: a summary line for its turns older than
    # `max_own_turns` (if any, and unless the layered summary covers them),
    # then its most recent turns verbatim, so it can pick up where it left
    # off instead of starting cold each time.
    def own_history_for(agent_name, earlier_work:)
      turns = own_turns_for(agent_name)
      recent = turns.last(@max_own_turns)
      older = turns.first(turns.size - recent.size)

      history = earlier_work ? [earlier_work_message(older)].compact : []
      recent.each { |turn| history.concat(turn_messages(turn)) }
      history
    end

    # @return [Hash, nil] one message listing the subjects of `turns`, or nil
    #   if there is nothing to list
    def earlier_work_message(turns)
      summary = summarize(turns.filter_map { |turn| turn[:task] && truncate(turn[:task]) })
      { role: "user", content: "[Your earlier work] #{summary}" } if summary
    end

    # Reconstructs every (task, response) pair previously produced by
    # `agent_name`, oldest first. `task` is nil if the response wasn't
    # directly preceded by a user message.
    def own_turns_for(agent_name)
      @messages.each_with_index.filter_map do |message, index|
        next unless message.role == :assistant && message.agent == agent_name

        { task: preceding_user_message(index), response: message.content }
      end
    end

    def turn_messages(turn)
      messages = []
      messages << { role: "user", content: turn[:task] } if turn[:task]
      messages << { role: "assistant", content: turn[:response] }
    end

    # Short, no-LLM summary of what agents OTHER than `agent_name` have been
    # asked to do, so `agent_name` has visibility without full pollution.
    def other_agents_summary(agent_name)
      subjects = @messages.each_with_index.filter_map do |message, index|
        next unless other_agent_response?(message, agent_name)

        preceding_task = preceding_user_message(index)
        next unless preceding_task

        "#{message.agent}: #{truncate(preceding_task)}"
      end

      summarize(subjects)
    end

    # Joins `subjects` (oldest first) into one line, keeping only the most
    # recent `max_summary_subjects` distinct ones and counting the rest, so
    # the line's length doesn't grow with the conversation.
    #
    # @return [String, nil] nil if there are no subjects
    def summarize(subjects)
      # Deduplicate keeping each subject's LAST occurrence, so a topic that
      # came up again recently isn't the first thing dropped by the cap.
      distinct = subjects.reverse.uniq.reverse
      return nil if distinct.empty?

      kept = distinct.last(@max_summary_subjects)
      omitted = distinct.size - kept.size
      line = kept.join("; ")
      omitted.positive? ? "(#{omitted} earlier omitted) #{line}" : line
    end

    def other_agent_response?(message, agent_name)
      message.role == :assistant && message.agent && message.agent != agent_name
    end

    # @return [String, nil] the content of the user message right before
    #   `@messages[index]`, or nil if there isn't one (e.g. this is the first
    #   message, or the previous entry wasn't a user turn).
    def exchange_ending_at(index)
      answer = @messages.fetch(index)
      { task: preceding_user_message(index), agent: answer.agent, response: answer.content }
    end

    def preceding_user_message(index)
      return nil unless index.positive?

      preceding = @messages[index - 1]
      preceding.content if preceding.role == :user
    end

    def truncate(text)
      return text if text.length <= SUBJECT_LENGTH

      "#{text[0, SUBJECT_LENGTH]}…"
    end

    def validate_limit(name, value, minimum:)
      return value if value.is_a?(Integer) && value >= minimum

      raise ArgumentError, "#{name} must be an Integer >= #{minimum}, got #{value.inspect}"
    end
  end
end
