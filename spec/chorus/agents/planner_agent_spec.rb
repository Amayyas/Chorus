# frozen_string_literal: true

RSpec.describe Chorus::Agents::PlannerAgent do
  let(:client) { instance_double(Chorus::Client) }
  let(:agents) { { coder: "Writes code.", research: "Answers factual questions." } }

  subject(:planner) { described_class.new(client: client, agents: agents) }

  def plan_answer(steps) = { steps: steps }.to_json

  it "is named :planner" do
    expect(planner.name).to eq(:planner)
  end

  it "describes itself" do
    expect(planner.description).to eq(described_class::DESCRIPTION)
  end

  it "plans with at most 5 steps by default" do
    expect(planner.max_steps).to eq(5)
  end

  it "lists the agents it can use, and the step limit, in its system prompt" do
    expect(planner.system_prompt).to include("- coder: Writes code.\n- research: Answers factual questions.")
      .and include("at most 5")
  end

  it "explains after, and that steps that don't need each other run at the same time, in its system prompt" do
    expect(planner.system_prompt).to include('list in "after" the numbers').and include("run at the same time")
  end

  it "accepts agent names as strings, and keeps the agents frozen" do
    agents = described_class.new(client: client, agents: { "writer" => "Drafts prose." }).agents

    expect(agents).to eq(writer: "Drafts prose.").and be_frozen
  end

  describe ".new" do
    it "rejects an empty set of agents" do
      expect { described_class.new(client: client, agents: {}) }
        .to raise_error(ArgumentError, "PlannerAgent needs at least one agent")
    end

    it "rejects agents without a description" do
      expect { described_class.new(client: client, agents: { coder: "Writes code.", silent: nil, blank: " " }) }
        .to raise_error(ArgumentError, "No description for agent(s): silent, blank")
    end

    it "rejects a max_steps that isn't a positive Integer" do
      [0, -1, 2.5, nil].each do |bad|
        expect { described_class.new(client: client, agents: agents, max_steps: bad) }
          .to raise_error(ArgumentError, "max_steps must be an Integer >= 1, got #{bad.inspect}")
      end
    end
  end

  describe "#plan" do
    let(:slice) { [{ role: "user", content: "Explain the Luhn checksum, then implement it" }] }

    def answer(text)
      allow(client).to receive(:chat).and_return(text)
    end

    it "returns the steps, each with a known agent, a task and the earlier steps it needs" do
      answer(plan_answer([{ agent: "research", task: "Explain Luhn", after: [] },
                          { agent: "coder", task: "Implement it", after: [1] }]))

      expect(planner.plan(slice)).to eq([{ agent: :research, task: "Explain Luhn", after: [] },
                                         { agent: :coder, task: "Implement it", after: [1] }])
    end

    it "sorts each step's after and drops repeats" do
      answer(plan_answer([{ agent: "research", task: "A", after: [] }, { agent: "research", task: "B", after: [] },
                          { agent: "coder", task: "C", after: [2, 1, 2] }]))

      expect(planner.plan(slice).last[:after]).to eq([1, 2])
    end

    it "asks with its system prompt and the slice, limiting agents to known names with a JSON schema" do
      answer(plan_answer([{ agent: "coder", task: "Implement it", after: [] }]))
      planner.plan(slice)

      step = {
        type: "object",
        properties: { agent: { type: "string", enum: %w[coder research] }, task: { type: "string" },
                      after: { type: "array", items: { type: "integer" } } },
        required: %w[agent task after],
        additionalProperties: false
      }
      expect(client).to have_received(:chat).with(
        system_prompt: planner.system_prompt, messages: slice, max_tokens: described_class::PLAN_MAX_TOKENS,
        output_schema: { type: "object", properties: { steps: { type: "array", items: step } },
                         required: ["steps"], additionalProperties: false },
        purpose: :plan, agent: :planner
      )
    end

    it "accepts exactly max_steps steps" do
      planner = described_class.new(client: client, agents: agents, max_steps: 2)
      answer(plan_answer(Array.new(2) { { agent: "coder", task: "Step", after: [] } }))

      expect(planner.plan(slice).size).to eq(2)
    end

    {
      "isn't JSON" => "Sure! Step 1...",
      "has no steps" => '{"steps": []}',
      "has no list of steps" => '{"steps": "research, then code"}',
      "has no steps key" => '{"plan": [{"agent": "coder", "task": "Do it"}]}',
      "isn't an object" => "[]",
      "has more steps than allowed" => { steps: Array.new(6) { { agent: "coder", task: "Step", after: [] } } }.to_json,
      "names an unknown agent" => '{"steps": [{"agent": "writer", "task": "Draft it", "after": []}]}',
      "has a step with no agent" => '{"steps": [{"task": "Draft it", "after": []}]}',
      "has a step that is a string" => '{"steps": ["coder"]}',
      "has a step that is a number" => '{"steps": [1]}',
      "has a step with no task" => '{"steps": [{"agent": "coder", "after": []}]}',
      "has a blank task" => '{"steps": [{"agent": "coder", "task": "  ", "after": []}]}',
      "has a task that isn't a string" => '{"steps": [{"agent": "coder", "task": 1, "after": []}]}',
      "has a step with no after" => '{"steps": [{"agent": "coder", "task": "Do it"}]}',
      "has an after that isn't a list" => '{"steps": [{"agent": "coder", "task": "Do it", "after": 1}]}',
      "has an after naming step 0" => '{"steps": [{"agent": "coder", "task": "Do it", "after": [0]}]}',
      "has a step that needs itself" => '{"steps": [{"agent": "coder", "task": "Do it", "after": [1]}]}',
      "has a step that needs a later one" =>
        '{"steps": [{"agent": "coder", "task": "A", "after": [2]}, {"agent": "coder", "task": "B", "after": []}]}',
      "has an after that isn't a number" => '{"steps": [{"agent": "coder", "task": "Do it", "after": ["x"]}]}'
    }.each do |problem, text|
      it "raises PlanningError when the answer #{problem}" do
        answer(text)

        expect { planner.plan(slice) }.to raise_error(Chorus::PlanningError, /: #{Regexp.escape(text.inspect)}\z/)
      end
    end

    {
      "Sure!" => "The plan is not JSON",
      '{"steps": []}' => "The plan has no steps",
      { steps: Array.new(6) { { agent: "coder", task: "Step" } } }.to_json => "The plan has 6 steps, more than 5",
      '{"steps": [{"agent": "writer", "task": "Draft it"}]}' => "A step names no known agent or has no task",
      '{"steps": [{"agent": "coder", "task": "Do it", "after": [1]}]}' =>
        'A step\'s "after" doesn\'t list only earlier steps'
    }.each do |text, reason|
      it "says why it can't run #{text[0, 30].inspect}: #{reason}" do
        answer(text)

        expect { planner.plan(slice) }.to raise_error(Chorus::PlanningError, "#{reason}: #{text.inspect}")
      end
    end
  end

  describe "#step_task" do
    it "gives the first step the request and its task" do
      expect(planner.step_task("Explain Luhn, then implement it", [], "Explain Luhn"))
        .to eq("<request>\nExplain Luhn, then implement it\n</request>\n\n<task>\nExplain Luhn\n</task>")
    end

    it "gives a later step the results of the steps it needs, in full, numbered as in the plan" do
      earlier = [{ number: 2, agent: :research, task: "Explain Luhn",
                   response: "Double every second digit... #{'x' * 500}" }]

      expect(planner.step_task("Explain Luhn, then implement it", earlier, "Implement it")).to eq(
        "<request>\nExplain Luhn, then implement it\n</request>\n\n" \
        "<earlier_steps>\n<step number=\"2\" agent=\"research\">\n<task>\nExplain Luhn\n</task>\n" \
        "<result>\nDouble every second digit... #{'x' * 500}\n</result>\n</step>\n</earlier_steps>\n\n" \
        "<task>\nImplement it\n</task>"
      )
    end
  end

  describe "#answer" do
    it "writes the answer from every step, with its own prompt" do
      steps = [{ agent: :research, task: "Explain Luhn", response: "It doubles digits" },
               { agent: :coder, task: "Implement it", response: "def luhn?(n) = ..." }]
      allow(client).to receive(:chat).and_return("Here's how it works, and the code")

      expect(planner.answer("Explain Luhn, then implement it", steps)).to eq("Here's how it works, and the code")
      expect(client).to have_received(:chat).with(
        system_prompt: described_class::ANSWER_PROMPT,
        messages: [{ role: "user", content: "<request>\nExplain Luhn, then implement it\n</request>\n\n<steps>\n" \
                                            "<step number=\"1\" agent=\"research\">\n<task>\nExplain Luhn\n</task>\n" \
                                            "<result>\nIt doubles digits\n</result>\n</step>\n" \
                                            "<step number=\"2\" agent=\"coder\">\n<task>\nImplement it\n</task>\n" \
                                            "<result>\ndef luhn?(n) = ...\n</result>\n</step>\n</steps>" }],
        agent: :planner
      )
    end

    it "passes on_text on to the client, to stream the answer (ADR 0018)" do
      on_text = ->(_text) {}
      allow(client).to receive(:chat).and_return("Done")

      planner.answer("Do it", [{ agent: :coder, task: "Do it", response: "ok" }], on_text: on_text)

      expect(client).to have_received(:chat).with(
        system_prompt: described_class::ANSWER_PROMPT, messages: [hash_including(role: "user")], agent: :planner,
        on_text: on_text
      )
    end
  end
end
