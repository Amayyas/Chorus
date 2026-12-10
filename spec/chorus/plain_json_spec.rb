# frozen_string_literal: true

require "open3"
require "rbconfig"

# #135. Once a spec has loaded ActiveSupport it stays loaded, so JSON
# without it is checked in a new Ruby process: that holds whatever order
# the specs run in.
RSpec.describe Chorus::PlainJSON do
  let(:zero) { Chorus::Usage::FIELDS.to_h { |field| [field, 0] } }
  let(:call) { Chorus::Usage::Call.new(purpose: :agent, agent: :coder, model: "m", **zero, input_tokens: 7) }
  let(:events) do
    [Chorus::Event::Text.new(text: "Hi"), Chorus::Event::Handoff.new(agent: :coder, task: "Do it"),
     Chorus::Event::Step.new(number: 1, agent: :web, task: "Look", status: :started),
     Chorus::Event::Search.new(query: "luhn", agent: :web)]
  end

  def plain(object) = JSON.parse(JSON.generate(object.to_h))

  it "gives a Usage::Call and every event as a JSON object of its fields" do
    [call, *events].each do |object|
      expect(JSON.parse(object.to_json)).to eq(plain(object))
      expect(object.as_json).to eq(object.to_h)
    end
    expect(JSON.parse(call.to_json)).to include("agent" => "coder", "input_tokens" => 7, "partial" => false)
  end

  it "gives them as objects inside other JSON too" do
    expect(JSON.parse(JSON.generate({ calls: [call], events: events })))
      .to eq("calls" => [plain(call)], "events" => events.map { |event| plain(event) })
  end

  it "does the same in a process without ActiveSupport" do
    script = <<~RUBY
      require "chorus"
      zero = Chorus::Usage::FIELDS.to_h { |field| [field, 0] }
      call = Chorus::Usage::Call.new(purpose: :agent, agent: :coder, model: "m", **zero)
      search = Chorus::Event::Search.new(query: "luhn", agent: :web)
      puts JSON.generate(active_support: !defined?(ActiveSupport).nil?, call: call.to_json,
                         events: JSON.generate([search]))
    RUBY
    output, error, status = Open3.capture3(RbConfig.ruby, "-I", File.expand_path("../../lib", __dir__), "-e", script)

    expect(status).to be_success, error
    result = JSON.parse(output)
    expect(result["active_support"]).to be(false)
    expect(JSON.parse(result["call"])).to include("purpose" => "agent", "partial" => false)
    expect(JSON.parse(result["events"])).to eq([{ "query" => "luhn", "agent" => "web" }])
  end
end
