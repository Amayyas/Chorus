# frozen_string_literal: true

# `rake live` sets this to run only the live smoke test (spec/live/), against
# the real API: no coverage, and no WebMock.
LIVE = ENV["CHORUS_LIVE"] == "1"

require "simplecov"
require "simplecov-cobertura"

# HTML for local browsing (coverage/index.html), Cobertura XML
# (coverage/coverage.xml) because Codecov's uploader doesn't understand
# SimpleCov's native .resultset.json format.
SimpleCov.formatters = [
  SimpleCov::Formatter::HTMLFormatter,
  SimpleCov::Formatter::CoberturaFormatter
]

LIVE || SimpleCov.start do
  skip "/spec/"
  # Example apps are exercised by specs but aren't part of the gem.
  skip "/examples/"
  # A regression floor, not an aspirational target: line coverage is 100%
  # since Client's specs exercise the real SDK against stubbed HTTP (#9).
  # The margin leaves room for a defensive line that's hard to reach.
  minimum_coverage 95
end

require "chorus"
# Blocks every real HTTP connection; Client specs stub the API with WebMock.
# Not loaded for a live run: webmock/rspec enables itself again as the suite
# starts, so WebMock.disable! here has no effect.
require "webmock/rspec" unless LIVE

Dir[File.join(__dir__, "support", "**", "*.rb")].each { |file| require file }

RSpec.configure do |config|
  config.expect_with :rspec do |expectations|
    expectations.include_chain_clauses_in_custom_matcher_descriptions = true
  end

  config.mock_with :rspec do |mocks|
    mocks.verify_partial_doubles = true
  end

  # Live examples make real, billed calls: only `rake live` runs them, and
  # then it runs nothing else.
  if LIVE
    config.filter_run :live
    config.after(:suite) { LiveReport.print }
  else
    config.filter_run_excluding :live
  end

  config.shared_context_metadata_behavior = :apply_to_host_groups
  config.filter_run_when_matching :focus
  config.example_status_persistence_file_path = ".rspec_status"
  config.disable_monkey_patching!
  config.order = :random
  Kernel.srand config.seed

  # Chorus.configure sets process-wide state; don't let one example leak it
  # into the next.
  config.after { Chorus.reset_configuration! }
end
