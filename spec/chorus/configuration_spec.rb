# frozen_string_literal: true

RSpec.describe Chorus::Configuration do
  it "starts every setting at the built-in default" do
    expect(described_class.new).to have_attributes(
      api_key: nil, model: "claude-opus-5-5", effort: "medium", fallbacks: true, max_tokens: 64_000,
      max_retries: 2, timeout: 600.0, max_own_turns: 5, max_summary_subjects: 10, router: :keyword,
      store: nil, handoffs: false, summaries: :subjects, on_usage: nil
    )
  end

  describe "Chorus.configure" do
    it "yields the configuration in effect and returns it" do
      returned = Chorus.configure { |config| config.model = "claude-sonnet-5-5" }

      expect(returned).to be(Chorus.configuration)
      expect(Chorus.configuration.model).to eq("claude-sonnet-5-5")
    end

    it "keeps settings from earlier calls" do
      Chorus.configure { |config| config.model = "claude-sonnet-5-5" }
      Chorus.configure { |config| config.effort = "high" }

      expect(Chorus.configuration).to have_attributes(model: "claude-sonnet-5-5", effort: "high")
    end
  end

  describe "Chorus.reset_configuration!" do
    it "restores the built-in defaults" do
      Chorus.configure { |config| config.model = "claude-sonnet-5-5" }

      fresh = Chorus.reset_configuration!

      expect(fresh).to be(Chorus.configuration)
      expect(Chorus.configuration.model).to eq("claude-opus-5-5")
    end
  end
end
