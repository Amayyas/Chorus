# frozen_string_literal: true

require "bundler/gem_tasks"
require "rspec/core/rake_task"
require "rubocop/rake_task"

RSpec::Core::RakeTask.new(:spec)
RuboCop::RakeTask.new(:rubocop)

task default: %i[spec rubocop]

desc "Run the live smoke test: real, billed calls to the Anthropic API (see README)"
task :live do
  require_relative "lib/chorus"
  begin
    Chorus::Client.new
  rescue Chorus::MissingAPIKeyError => e
    abort "#{e.message}\nNothing was sent. Run `ant auth login`, or set ANTHROPIC_API_KEY, then try again."
  end
  sh({ "CHORUS_LIVE" => "1" }, "bundle exec rspec spec/live --format documentation")
end
