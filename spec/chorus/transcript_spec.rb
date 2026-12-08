# frozen_string_literal: true

RSpec.describe Chorus::Transcript do
  def message(role, content, agent = nil) = Chorus::Context::Message.new(role: role, content: content, agent: agent)

  describe ".exchanges" do
    it "groups each user message with what was recorded after it" do
      welcome = message(:assistant, "Welcome!", :research)
      question = message(:user, "Fix my bug")
      answer = message(:assistant, "Fixed", :coder)
      thanks = message(:user, "Thanks")

      expect(described_class.exchanges([welcome, question, answer, thanks]))
        .to eq([[welcome], [question, answer], [thanks]])
    end

    it "is empty for an empty conversation" do
      expect(described_class.exchanges([])).to eq([])
    end
  end

  describe ".lines" do
    let(:exchanges) do
      Array.new(3) { |index| [message(:user, "q#{index}"), message(:assistant, "a#{index}", :research)] }
    end

    it "writes one line per message, with its speaker" do
      expect(described_class.lines(exchanges, 3))
        .to eq(["User: q0", "research: a0", "User: q1", "research: a1", "User: q2", "research: a2"])
    end

    it "counts the exchanges past max_turns on a first line" do
      expect(described_class.lines(exchanges, 1)).to eq(["(2 earlier exchanges omitted)", "User: q2", "research: a2"])
      expect(described_class.lines(exchanges, 2).first).to eq("(1 earlier exchange omitted)")
    end

    it "names an answer recorded without an agent \"Assistant\"" do
      expect(described_class.lines([[message(:assistant, "Note")]], 1)).to eq(["Assistant: Note"])
    end

    it "says so when nothing has been said" do
      expect(described_class.lines([], 5)).to eq(["(nothing has been said yet)"])
    end
  end
end
