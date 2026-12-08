# frozen_string_literal: true

RSpec.describe Chorus::Context do
  subject(:context) { described_class.new }

  describe "#full_history" do
    it "returns every message that was recorded, in order" do
      context.add_message(role: :user, content: "Hello")
      context.add_message(role: :assistant, content: "Hi!", agent: :research)

      expect(context.full_history.map(&:content)).to eq(["Hello", "Hi!"])
    end

    it "does not expose the internal array (mutating the result is safe)" do
      context.add_message(role: :user, content: "Hello")
      context.full_history << "tampering"

      expect(context.full_history.size).to eq(1)
    end
  end

  describe "#slice_for" do
    it "always includes the current task as the last message" do
      slice = context.slice_for(:coder, "Fix this bug")

      expect(slice.last).to eq(role: "user", content: "Fix this bug")
    end

    it "includes no history on the very first task" do
      slice = context.slice_for(:coder, "Fix this bug")

      expect(slice).to eq([{ role: "user", content: "Fix this bug" }])
    end

    it "includes this agent's own previous (task, response) pair for continuity" do
      context.add_message(role: :user, content: "Write a sort function")
      context.add_message(role: :assistant, content: "Here is a sort function", agent: :coder)

      slice = context.slice_for(:coder, "Now add tests for it")

      expect(slice).to eq(
        [
          { role: "user", content: "Write a sort function" },
          { role: "assistant", content: "Here is a sort function" },
          { role: "user", content: "Now add tests for it" }
        ]
      )
    end

    it "does not include another agent's previous exchanges verbatim" do
      context.add_message(role: :user, content: "What is the capital of France?")
      context.add_message(role: :assistant, content: "Paris", agent: :research)

      slice = context.slice_for(:coder, "Write a sort function")

      expect(slice).not_to include(hash_including(content: "Paris"))
      expect(slice).not_to include(hash_including(content: "What is the capital of France?"))
    end

    it "includes a short summary of other agents' activity for visibility" do
      context.add_message(role: :user, content: "What is the capital of France?")
      context.add_message(role: :assistant, content: "Paris", agent: :research)

      slice = context.slice_for(:coder, "Write a sort function")

      summary_message = slice.first
      expect(summary_message[:role]).to eq("user")
      expect(summary_message[:content]).to include("[Other agents' context]")
      expect(summary_message[:content]).to include("research")
      expect(summary_message[:content]).to include("What is the capital of France?")
    end

    it "truncates long subjects in the other-agents summary" do
      long_task = "a" * 200
      context.add_message(role: :user, content: long_task)
      context.add_message(role: :assistant, content: "some answer", agent: :research)

      slice = context.slice_for(:coder, "current task")

      expect(slice.first[:content].length).to be < long_task.length
    end

    it "combines own continuity history with the other-agents summary" do
      context.add_message(role: :user, content: "What is the capital of France?")
      context.add_message(role: :assistant, content: "Paris", agent: :research)
      context.add_message(role: :user, content: "Write a sort function")
      context.add_message(role: :assistant, content: "Here is a sort function", agent: :coder)

      slice = context.slice_for(:coder, "Now add tests for it")

      expect(slice.size).to eq(4)
      expect(slice[0][:content]).to include("[Other agents' context]")
      expect(slice[1]).to eq(role: "user", content: "Write a sort function")
      expect(slice[2]).to eq(role: "assistant", content: "Here is a sort function")
      expect(slice[3]).to eq(role: "user", content: "Now add tests for it")
    end
  end

  describe "#transcript_for" do
    def content(context, max_turns: 30)
      slice = context.transcript_for("What did I ask?", max_turns: max_turns)
      expect(slice.size).to eq(1)
      expect(slice.first[:role]).to eq("user")
      slice.first[:content]
    end

    it "shows every exchange in full, with its speaker, then the question" do
      context.record_turn(user_message: "Fix my parser", response: "Here's the fix", agent: :coder)
      context.record_turn(user_message: "What is Ruby?", response: "A language", agent: :research)

      expect(content(context)).to eq(<<~TRANSCRIPT.chomp)
        <transcript>
        User: Fix my parser

        coder: Here's the fix

        User: What is Ruby?

        research: A language
        </transcript>

        <question>
        What did I ask?
        </question>
      TRANSCRIPT
    end

    it "keeps only the last max_turns exchanges and counts the rest" do
      5.times { |i| context.record_turn(user_message: "task #{i}", response: "answer #{i}", agent: :coder) }

      transcript = content(context, max_turns: 2)

      expect(transcript).to include("(3 earlier exchanges omitted)", "User: task 3", "coder: answer 4")
      expect(transcript).not_to include("task 2")
    end

    it "says \"exchange\" for a single omitted one" do
      2.times { |i| context.record_turn(user_message: "task #{i}", response: "answer #{i}", agent: :coder) }

      expect(content(context, max_turns: 1)).to include("(1 earlier exchange omitted)")
    end

    it "shows full answers, not truncated subjects" do
      long_answer = "x" * 500
      context.record_turn(user_message: "Explain", response: long_answer, agent: :research)

      expect(content(context)).to include("research: #{long_answer}")
    end

    it "keeps messages recorded before the first user message, and unattributed replies" do
      context.add_message(role: :assistant, content: "Welcome!")
      context.add_message(role: :user, content: "Hi")

      expect(content(context)).to include("Assistant: Welcome!\n\nUser: Hi")
    end

    it "says so when nothing has been said yet" do
      expect(content(context)).to include("<transcript>\n(nothing has been said yet)\n</transcript>")
    end
  end

  describe "#last_exchange" do
    it "is nil before any agent has answered" do
      context.add_message(role: :user, content: "Hello")

      expect(context.last_exchange).to be_nil
    end

    it "is the latest answer, in full, with the message it answered" do
      context.record_turn(user_message: "Fix this bug", response: "Fixed", agent: :coder)
      context.record_turn(user_message: "What is Ruby?", response: "A language. #{'x' * 500}", agent: :research)

      expect(context.last_exchange).to eq(task: "What is Ruby?", agent: :research,
                                          response: "A language. #{'x' * 500}")
    end

    it "skips the answers of the agents it excludes" do
      context.record_turn(user_message: "Fix this bug", response: "Fixed", agent: :coder)
      context.record_turn(user_message: "Review that", response: "Looks fine", agent: :reviewer)

      expect(context.last_exchange(excluding: [:reviewer]))
        .to eq(task: "Fix this bug", agent: :coder, response: "Fixed")
    end

    it "is nil if every answer is by an excluded agent" do
      context.record_turn(user_message: "Review this", response: "Nothing to review", agent: :reviewer)

      expect(context.last_exchange(excluding: [:reviewer])).to be_nil
    end

    it "skips assistant messages recorded without an agent" do
      context.record_turn(user_message: "Fix this bug", response: "Fixed", agent: :coder)
      context.add_message(role: :assistant, content: "(system note)")

      expect(context.last_exchange).to eq(task: "Fix this bug", agent: :coder, response: "Fixed")
    end

    it "skips user messages, even ones recorded with an agent" do
      context.record_turn(user_message: "Fix this bug", response: "Fixed", agent: :coder)
      context.add_message(role: :user, content: "Thanks", agent: :research)

      expect(context.last_exchange).to eq(task: "Fix this bug", agent: :coder, response: "Fixed")
    end

    it "has no task when the answer wasn't preceded by a user message" do
      context.add_message(role: :assistant, content: "Welcome!", agent: :research)

      expect(context.last_exchange).to eq(task: nil, agent: :research, response: "Welcome!")
    end
  end

  describe "#last_agent" do
    it "is nil before any agent has answered" do
      context.add_message(role: :user, content: "Hello")

      expect(context.last_agent).to be_nil
    end

    it "is the agent that answered the most recent turn" do
      context.record_turn(user_message: "Fix this bug", response: "Fixed", agent: :coder)
      context.record_turn(user_message: "What is Ruby?", response: "A language", agent: :research)
      context.add_message(role: :user, content: "And Python?")

      expect(context.last_agent).to eq(:research)
    end

    it "skips assistant messages recorded without an agent" do
      context.record_turn(user_message: "Fix this bug", response: "Fixed", agent: :coder)
      context.add_message(role: :assistant, content: "(system note)")

      expect(context.last_agent).to eq(:coder)
    end
  end

  describe "#record_turn" do
    it "appends the user message and the agent's reply as an adjacent pair" do
      context.record_turn(user_message: "Write a sort function", response: "Here it is", agent: :coder)

      expect(context.full_history).to match(
        [
          have_attributes(role: :user, content: "Write a sort function", agent: nil, timestamp: kind_of(Time)),
          have_attributes(role: :assistant, content: "Here it is", agent: :coder, timestamp: kind_of(Time))
        ]
      )
    end

    it "is replayed to the agent like any other turn" do
      context.record_turn(user_message: "Write a sort function", response: "Here it is", agent: :coder)

      expect(context.slice_for(:coder, "Add tests")).to eq(
        [
          { role: "user", content: "Write a sort function" },
          { role: "assistant", content: "Here it is" },
          { role: "user", content: "Add tests" }
        ]
      )
    end
  end

  # ADR 0005. MRI's global VM lock hides most races on a bare Array, so these
  # check the guarantee as a whole (nothing lost, every pair intact, every
  # read consistent) rather than trying to provoke a specific interleaving.
  describe "when shared across threads" do
    let(:threads) { 8 }
    let(:turns_per_thread) { 100 }

    def record_concurrently
      Array.new(threads) do |thread|
        Thread.new do
          turns_per_thread.times do |turn|
            context.record_turn(user_message: "task #{thread}-#{turn}", response: "answer #{thread}-#{turn}",
                                agent: thread.even? ? :coder : :research)
          end
        end
      end.each(&:join)
    end

    it "keeps every turn, each question directly followed by its own reply" do
      record_concurrently

      pairs = context.full_history.each_slice(2).map { |question, reply| [question.content, reply.content] }
      expect(pairs.size).to eq(threads * turns_per_thread)
      expect(pairs).to all(satisfy { |question, reply| reply == question.sub("task", "answer") })
    end

    it "only ever lets readers see whole turns" do
      snapshots = Queue.new
      reader = Thread.new do
        200.times do
          snapshots << context.full_history.size
          context.slice_for(:coder, "next task")
        end
      end

      record_concurrently
      reader.join

      expect(Array.new(snapshots.size) { snapshots.pop }).to all(be_even)
    end
  end

  # ADR 0008. A plain in-memory store stands in for FileStore, so these
  # stay filesystem-free; FileStore has its own spec.
  describe "with a store" do
    let(:store_class) do
      Class.new do
        attr_reader :saved

        def initialize = @saved = Hash.new { |hash, id| hash[id] = [] }
        def load(id) = saved[id].map { |message| message.transform_keys(&:to_s) }
        def append(id, messages) = saved[id].concat(messages)
      end
    end
    let(:store) { store_class.new }

    def saved_context = described_class.new(store: store, conversation_id: "abc")

    it "saves each exchange through the store, in one append" do
      allow(store).to receive(:append).and_call_original

      saved_context.record_turn(user_message: "Fix my bug", response: "Fixed", agent: :coder)

      expect(store).to have_received(:append).once.with(
        "abc",
        [
          { role: "user", content: "Fix my bug", agent: nil, timestamp: match(/\A\d{4}-\d\d-\d\dT.*Z\z/) },
          { role: "assistant", content: "Fixed", agent: "coder", timestamp: match(/Z\z/) }
        ]
      )
    end

    it "saves a single message added with add_message" do
      saved_context.add_message(role: :user, content: "Hello")

      expect(store.saved["abc"].map { |message| message[:content] }).to eq(["Hello"])
    end

    it "loads the saved history when created, so a new context continues the conversation" do
      saved_context.record_turn(user_message: "Write a sort function", response: "Here it is", agent: :coder)

      reloaded = saved_context

      expect(reloaded.full_history).to match(
        [
          have_attributes(role: :user, content: "Write a sort function", agent: nil, timestamp: kind_of(Time)),
          have_attributes(role: :assistant, content: "Here it is", agent: :coder)
        ]
      )
      expect(reloaded.slice_for(:coder, "Add tests")).to include({ role: "assistant", content: "Here it is" })
      expect(reloaded.last_agent).to eq(:coder)
    end

    it "keeps timestamps to the microsecond (truncated, as ISO 8601 with 6 digits writes them)" do
      original = saved_context.tap { |context| context.add_message(role: :user, content: "Hi") }

      expect(saved_context.full_history.first.timestamp).to eq(original.full_history.first.timestamp.floor(6))
    end

    it "records nothing in memory when the store fails" do
      context = saved_context
      allow(store).to receive(:append).and_raise(Errno::ENOSPC)

      expect { context.record_turn(user_message: "Hi", response: "Hello", agent: :research) }
        .to raise_error(Errno::ENOSPC)
      expect(context.full_history).to be_empty
    end

    it "has the conversation id" do
      expect(saved_context.conversation_id).to eq("abc")
    end

    it "uses Chorus.configuration.store by default" do
      Chorus.configure { |config| config.store = store }

      described_class.new(conversation_id: "abc").add_message(role: :user, content: "Hi")

      expect(store.saved["abc"].size).to eq(1)
    end

    it "stays in memory without a conversation id, even with a store configured" do
      Chorus.configure { |config| config.store = store }
      allow(store).to receive(:append)

      described_class.new.add_message(role: :user, content: "Hi")

      expect(store).not_to have_received(:append)
    end

    it "rejects a conversation id with no store" do
      expect { described_class.new(conversation_id: "abc") }
        .to raise_error(ArgumentError, /conversation_id needs a store/)
    end

    it "accepts symbol keys from a store's load" do
      symbol_store = instance_double(Chorus::Stores::FileStore, load: [
                                       { role: "user", content: "Hi", agent: nil, timestamp: "2026-12-07T15:02:11Z" }
                                     ])

      context = described_class.new(store: symbol_store, conversation_id: "abc")

      expect(context.full_history.first).to have_attributes(role: :user, content: "Hi")
    end
  end

  describe "with summaries on" do
    # Answers "summary of N exchange(s)", or nil once told to fail.
    let(:summarizer) do
      Class.new do
        attr_accessor :failing
        attr_reader :calls

        def initialize = @calls = 0

        def summarize(_summary, lines)
          @calls += 1
          "summary of #{lines.count { |line| line.start_with?('User:') }} new exchange(s)" unless failing
        end

        def merge(summaries) = "merged #{summaries.size}"
      end.new
    end

    subject(:context) { described_class.new(summaries: summarizer, max_own_turns: 1) }

    before do
      context.record_turn(user_message: "Fix my parser", response: "Fixed", agent: :coder)
      context.record_turn(user_message: "Is the gem maintained?", response: "No, it's deprecated", agent: :research)
      context.record_turn(user_message: "Now add tests", response: "Added", agent: :coder)
    end

    it "replaces both subject lines with the layered summary, and keeps recent turns verbatim" do
      expect(context.slice_for(:coder, "Next task")).to eq(
        [{ role: "user", content: "[Conversation so far]\nExchanges 1–3: summary of 3 new exchange(s)" },
         { role: "user", content: "Now add tests" },
         { role: "assistant", content: "Added" },
         { role: "user", content: "Next task" }]
      )
    end

    it "makes no summary call until a new exchange is recorded" do
      context.slice_for(:coder, "Next task")
      context.slice_for(:research, "Another task")
      expect(summarizer.calls).to eq(1)

      context.record_turn(user_message: "Thanks", response: "You're welcome", agent: :research)
      expect(context.slice_for(:coder, "Next task").first[:content])
        .to eq("[Conversation so far]\nExchanges 1–4: summary of 1 new exchange(s)")
    end

    it "falls back to the subject lines when the summary call fails" do
      summarizer.failing = true

      expect(context.slice_for(:coder, "Next task")).to eq(
        [{ role: "user", content: "[Other agents' context] research: Is the gem maintained?" },
         { role: "user", content: "[Your earlier work] Fix my parser" },
         { role: "user", content: "Now add tests" },
         { role: "assistant", content: "Added" },
         { role: "user", content: "Next task" }]
      )
    end

    it "leaves the memory agent's transcript alone" do
      expect(context.transcript_for("What did I ask?", max_turns: 30).first[:content]).not_to include("summary")
      expect(summarizer.calls).to eq(0)
    end

    it "makes the summary call without holding the lock" do
      # Records a turn from another thread while summarizing: that would
      # wait forever (cut short after 2 s) if the lock were held.
      recording = Class.new do
        attr_accessor :context
        attr_reader :recorded_meanwhile

        def summarize(_summary, _lines)
          writer = Thread.new { context.record_turn(user_message: "Meanwhile", response: "Recorded", agent: :web) }
          @recorded_meanwhile = !writer.join(2).nil?
          "summary"
        end

        def merge(_summaries) = "merged"
      end.new
      context = described_class.new(summaries: recording)
      recording.context = context
      context.record_turn(user_message: "Hi", response: "Hello", agent: :research)

      context.slice_for(:coder, "Next task")

      expect(recording.recorded_meanwhile).to be(true)
    end

    it "sends no summary message before anything has been said" do
      expect(described_class.new(summaries: summarizer).slice_for(:coder, "First task"))
        .to eq([{ role: "user", content: "First task" }])
    end

    context "with a store that saves summaries" do
      let(:store) do
        Class.new do
          attr_reader :saved, :summaries

          def initialize
            @saved = Hash.new { |hash, id| hash[id] = [] }
            @summaries = Hash.new { |hash, id| hash[id] = [] }
          end

          def load(id) = saved[id].map { |message| message.transform_keys(&:to_s) }
          def append(id, messages) = saved[id].concat(messages)
          def load_summaries(id) = summaries[id].map { |summary| summary.transform_keys(&:to_s) }
          def append_summary(id, summary) = summaries[id] << summary
        end.new
      end

      def stored_context = described_class.new(store: store, conversation_id: "abc", summaries: summarizer)

      def record(context, count)
        count.times { |index| context.record_turn(user_message: "Question #{index}", response: "Answer", agent: :web) }
      end

      it "saves each sealed summary, and a later context starts from it" do
        first = stored_context
        record(first, 10)
        first.slice_for(:coder, "Next task")

        expect(store.summaries).to eq("abc" => [{ level: 1, from: 1, to: 10, text: "summary of 10 new exchange(s)" }])

        record(first, 2)
        expect(stored_context.slice_for(:coder, "Next task").first[:content]).to eq(
          "[Conversation so far]\nExchanges 1–10: summary of 10 new exchange(s)\n\n" \
          "Exchanges 11–12: summary of 2 new exchange(s)"
        )
      end
    end

    { "neither" => [], "only load_summaries" => [:load_summaries],
      "only append_summary" => [:append_summary] }.each do |kind, methods|
      it "keeps summaries in memory with a store that has #{kind} of the summary methods" do
        store = Class.new do
          def load(_id) = []
          def append(_id, _messages) = nil
          methods.each { |method| define_method(method) { |*| raise "#{method} called" } }
        end.new
        context = described_class.new(store: store, conversation_id: "abc", summaries: summarizer)
        context.record_turn(user_message: "Hi", response: "Hello", agent: :research)

        expect(context.slice_for(:coder, "Next task").first[:content])
          .to eq("[Conversation so far]\nExchange 1: summary of 1 new exchange(s)")
      end
    end
  end

  describe ".new" do
    it "uses subject lines by default" do
      expect(described_class.new.instance_variable_get(:@layered_summary)).to be_nil
    end

    it "builds a default summarizer for summaries: :llm" do
      Chorus.configure { |config| config.api_key = "test-key" }
      allow(Chorus::LayeredSummary).to receive(:new).and_call_original

      expect(described_class.new(summaries: :llm).instance_variable_get(:@layered_summary))
        .to be_a(Chorus::LayeredSummary)
      expect(Chorus::LayeredSummary).to have_received(:new).with(an_instance_of(Chorus::Summarizer))
    end

    it "takes the summaries setting from Chorus.configure" do
      Chorus.configure do |config|
        config.api_key = "test-key"
        config.summaries = :llm
      end

      expect(described_class.new.instance_variable_get(:@layered_summary)).to be_a(Chorus::LayeredSummary)
    end

    it "rejects any other summaries value" do
      expect { described_class.new(summaries: :fancy) }.to raise_error(
        ArgumentError, "summaries must be :subjects, :llm or a summarizer (with summarize and merge), got :fancy"
      )
    end

    it "rejects a summarizer that can't merge" do
      summarizer = Class.new { def summarize(_summary, _lines) = "summary" }.new

      expect { described_class.new(summaries: summarizer) }.to raise_error(ArgumentError, /with summarize and merge/)
    end

    it "rejects a summarizer that can only merge" do
      summarizer = Class.new { def merge(_summaries) = "merged" }.new

      expect { described_class.new(summaries: summarizer) }.to raise_error(ArgumentError, /with summarize and merge/)
    end

    it "defaults to 5 own turns and 10 summary subjects" do
      expect(context).to have_attributes(max_own_turns: 5, max_summary_subjects: 10)
    end

    it "accepts 0 own turns (fold everything) and 1 summary subject" do
      context = described_class.new(max_own_turns: 0, max_summary_subjects: 1)

      expect(context).to have_attributes(max_own_turns: 0, max_summary_subjects: 1)
    end

    it "rejects a negative max_own_turns" do
      expect { described_class.new(max_own_turns: -1) }
        .to raise_error(ArgumentError, "max_own_turns must be an Integer >= 0, got -1")
    end

    it "rejects a max_summary_subjects below 1" do
      expect { described_class.new(max_summary_subjects: 0) }
        .to raise_error(ArgumentError, "max_summary_subjects must be an Integer >= 1, got 0")
    end

    it "rejects a non-Integer limit" do
      expect { described_class.new(max_own_turns: 2.5) }
        .to raise_error(ArgumentError, "max_own_turns must be an Integer >= 0, got 2.5")
    end

    context "with limits set by Chorus.configure" do
      before do
        Chorus.configure do |config|
          config.max_own_turns = 8
          config.max_summary_subjects = 3
        end
      end

      it "uses them by default" do
        expect(described_class.new).to have_attributes(max_own_turns: 8, max_summary_subjects: 3)
      end

      it "lets an argument override them" do
        expect(described_class.new(max_own_turns: 1)).to have_attributes(max_own_turns: 1, max_summary_subjects: 3)
      end

      it "rejects an invalid configured limit when the context is created" do
        Chorus.configure { |config| config.max_summary_subjects = 0 }

        expect { described_class.new }
          .to raise_error(ArgumentError, "max_summary_subjects must be an Integer >= 1, got 0")
      end
    end
  end

  describe "#slice_for in a long conversation" do
    # Records `count` (task, response) turns for `agent`, numbered from `from`.
    def record_turns(context, agent, count, from: 1)
      count.times do |offset|
        number = from + offset
        context.add_message(role: :user, content: "#{agent} task #{number}")
        context.add_message(role: :assistant, content: "#{agent} answer #{number}", agent: agent)
      end
    end

    it "replays only the most recent max_own_turns pairs verbatim" do
      context = described_class.new(max_own_turns: 2)
      record_turns(context, :coder, 4)

      slice = context.slice_for(:coder, "next")

      expect(slice.drop(1)).to eq(
        [
          { role: "user", content: "coder task 3" },
          { role: "assistant", content: "coder answer 3" },
          { role: "user", content: "coder task 4" },
          { role: "assistant", content: "coder answer 4" },
          { role: "user", content: "next" }
        ]
      )
    end

    it "folds older own turns into a single summary line of their subjects" do
      context = described_class.new(max_own_turns: 2)
      record_turns(context, :coder, 4)

      slice = context.slice_for(:coder, "next")

      expect(slice.first).to eq(role: "user", content: "[Your earlier work] coder task 1; coder task 2")
      expect(slice).not_to include(hash_including(content: "coder answer 1"))
    end

    it "folds every own turn when max_own_turns is 0" do
      context = described_class.new(max_own_turns: 0)
      record_turns(context, :coder, 2)

      slice = context.slice_for(:coder, "next")

      expect(slice).to eq(
        [
          { role: "user", content: "[Your earlier work] coder task 1; coder task 2" },
          { role: "user", content: "next" }
        ]
      )
    end

    it "adds no earlier-work line while the agent is within max_own_turns" do
      context = described_class.new(max_own_turns: 2)
      record_turns(context, :coder, 2)

      slice = context.slice_for(:coder, "next")

      expect(slice).not_to include(hash_including(content: a_string_including("[Your earlier work]")))
    end

    it "truncates long subjects in the earlier-work line" do
      context = described_class.new(max_own_turns: 0)
      context.add_message(role: :user, content: "a" * 200)
      context.add_message(role: :assistant, content: "done", agent: :coder)

      slice = context.slice_for(:coder, "next")

      expect(slice.first[:content]).to eq("[Your earlier work] #{'a' * described_class::SUBJECT_LENGTH}…")
    end

    it "lists only the most recent max_summary_subjects in the other-agents summary" do
      context = described_class.new(max_summary_subjects: 2)
      record_turns(context, :research, 5)

      slice = context.slice_for(:coder, "next")

      expect(slice.first[:content]).to eq(
        "[Other agents' context] (3 earlier omitted) research: research task 4; research: research task 5"
      )
    end

    it "caps the earlier-work line at max_summary_subjects too" do
      context = described_class.new(max_own_turns: 1, max_summary_subjects: 2)
      record_turns(context, :coder, 5)

      slice = context.slice_for(:coder, "next")

      expect(slice.first[:content]).to eq("[Your earlier work] (2 earlier omitted) coder task 3; coder task 4")
    end

    it "keeps a repeated subject once, in the position of its latest occurrence" do
      context = described_class.new(max_summary_subjects: 2)
      context.add_message(role: :user, content: "status?")
      context.add_message(role: :assistant, content: "fine", agent: :research)
      context.add_message(role: :user, content: "who wrote it?")
      context.add_message(role: :assistant, content: "someone", agent: :research)
      context.add_message(role: :user, content: "status?")
      context.add_message(role: :assistant, content: "still fine", agent: :research)

      slice = context.slice_for(:coder, "next")

      expect(slice.first[:content]).to eq("[Other agents' context] research: who wrote it?; research: status?")
    end

    # Acceptance test for #4: past the caps, a longer conversation must not
    # make the slice any bigger. Both runs have two-digit "omitted" counts,
    # so their slices are byte-for-byte the same length.
    it "stays the same size whether the conversation is 50 or 100 turns long" do
      slice_after = lambda do |turns_per_agent|
        context = described_class.new
        turns_per_agent.times do |index|
          record_turns(context, :research, 1, from: index + 10)
          record_turns(context, :coder, 1, from: index + 10)
        end
        context.slice_for(:coder, "next")
      end

      short = slice_after.call(25)
      long = slice_after.call(50)

      expect(long.size).to eq(short.size).and eq(1 + 1 + (2 * 5) + 1)
      expect(long.sum { |message| message[:content].length })
        .to eq(short.sum { |message| message[:content].length })
    end
  end
end
