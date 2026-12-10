# frozen_string_literal: true

# What the live smoke test (spec/live/) used, printed at the end of the run.
module LiveReport
  @calls = []
  @lock = Mutex.new

  class << self
    # @param call [Chorus::Usage::Call]
    def record(call)
      @lock.synchronize { @calls << call }
    end

    # Prints each model's calls and tokens, through RSpec's reporter.
    def print
      return if @calls.empty?

      reporter = RSpec.configuration.reporter
      reporter.message("\nEvery call, by model:")
      @calls.group_by(&:model).each do |model, calls|
        tokens = "#{calls.sum(&:input_tokens)} input and #{calls.sum(&:output_tokens)} output tokens"
        reporter.message("  #{model}: #{calls.size} call(s), #{tokens}, " \
                         "#{calls.sum(&:web_search_requests)} web search(es)")
      end
    end
  end
end
