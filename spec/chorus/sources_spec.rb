# frozen_string_literal: true

RSpec.describe Chorus::Sources do
  describe ".options" do
    let(:agent) { Class.new { def call(_slice, on_source: nil) = on_source }.new }

    it "gives an on_source that adds each source, by the agent, to sources" do
      sources = []

      described_class.options(agent, :web, sources).fetch(:on_source).call("https://a.example", "A")

      expect(sources).to eq([{ url: "https://a.example", title: "A", agent: :web }])
    end

    it "gives nothing for an agent whose call doesn't take on_source" do
      custom = Class.new { def call(_slice) = "answer" }.new

      expect(described_class.options(custom, :custom, [])).to eq({})
    end
  end

  describe ".unique" do
    it "keeps the first source of each URL, in order" do
      sources = [{ url: "a", title: "first", agent: :web }, { url: "b", title: nil, agent: :web },
                 { url: "a", title: "second", agent: :coder }]

      expect(described_class.unique(sources)).to eq(sources.first(2))
    end
  end
end
