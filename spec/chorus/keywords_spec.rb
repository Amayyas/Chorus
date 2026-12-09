# frozen_string_literal: true

RSpec.describe Chorus::Keywords do
  def accepted?(callable, keyword = :on_text) = described_class.accepted?(callable, keyword)

  it "accepts an optional or required keyword of that name, among other parameters" do
    expect(accepted?(->(slice, on_text: nil) {})).to be(true)
    expect(accepted?(->(slice, on_text:) {})).to be(true)
  end

  it "accepts any keyword through **options" do
    expect(accepted?(->(**) {})).to be(true)
  end

  it "rejects a method without it, or with a positional parameter of that name" do
    expect(accepted?(->(slice) {})).to be(false)
    expect(accepted?(->(tool_handler: nil) {})).to be(false)
    expect(accepted?(->(on_text) {})).to be(false)
  end
end
