# frozen_string_literal: true

RSpec.describe Chorus::StepRunner do
  def step(task, after = []) = { agent: :coder, task: task, after: after }

  def run(steps, &) = described_class.new(steps).run(&)

  it "returns every step's result, in plan order" do
    expect(run([step("A"), step("B", [1])]) { |step, _| "result of #{step[:task]}" })
      .to eq(["result of A", "result of B"])
  end

  it "gives each step its own number, counted from 1" do
    expect(run([step("A"), step("B"), step("C", [1, 2])]) { |_, _, number| number }).to eq([1, 2, 3])
  end

  it "returns nothing for no steps" do
    expect(run([]) { raise "not called" }).to eq([])
  end

  it "runs steps that don't need each other at the same time, keeping their results in plan order" do
    b_done = Queue.new
    results = run([step("A"), step("B")]) do |step, _|
      if step[:task] == "A"
        b_done.pop(timeout: 5) ? "A, after B" : "A, alone"
      else
        b_done << true
        "B"
      end
    end

    expect(results).to eq(["A, after B", "B"])
  end

  it "starts a step once every step it lists is done, handing it only those, numbered, with their results" do
    handed = Queue.new
    c_started = Queue.new
    run([step("A"), step("B"), step("C"), step("D", [1, 3])]) do |step, earlier|
      handed << [step[:task], earlier]
      c_started << true if step[:task] == "D"
      # A ends last, giving D the chance to start too early.
      c_started.pop(timeout: 0.2) if step[:task] == "A"
      "result of #{step[:task]}"
    end

    expect(Array.new(handed.size) { handed.pop }.to_h["D"])
      .to eq([step("A").merge(number: 1, response: "result of A"), step("C").merge(number: 3, response: "result of C")])
  end

  it "runs a chain in order" do
    order = Queue.new
    run([step("A"), step("B", [1]), step("C", [2])]) { |step, _| order << step[:task] }

    expect(Array.new(order.size) { order.pop }).to eq(%w[A B C])
  end

  describe "when a step raises" do
    it "lets the steps running finish, starts no new step, and raises the error" do
      a_thread = Queue.new
      finished = Queue.new
      expect do
        run([step("A"), step("B"), step("C", [2])]) do |step, _|
          case step[:task]
          when "A" then a_thread << Thread.current
                        raise "boom"
          # B ends once A's failure is in.
          when "B" then a_thread.pop.join
          end
          finished << step[:task]
        end
      end.to raise_error("boom")

      expect(Array.new(finished.size) { finished.pop }).to eq(["B"])
    end

    it "raises the first error when several steps raise" do
      a_thread = Queue.new
      expect do
        run([step("A"), step("B")]) do |step, _|
          if step[:task] == "A"
            a_thread << Thread.current
            raise "first"
          end
          a_thread.pop.join
          raise "second"
        end
      end.to raise_error("first")
    end

    it "raises errors that aren't StandardError too" do
      fatal = Class.new(Exception) # rubocop:disable Lint/InheritException -- what the runner must still pass on
      expect { run([step("A")]) { raise fatal } }.to raise_error(fatal)
    end
  end
end
