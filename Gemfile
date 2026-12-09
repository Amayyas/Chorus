# frozen_string_literal: true

source "https://rubygems.org"

gemspec

# Only for Chorus::Stores::ActiveRecordStore's specs, which run against a
# SQLite file (ADR 0017). Apps that use the store bring their own
# ActiveRecord: it isn't a dependency of the gem.
gem "activerecord", "~> 8.1", require: false
gem "bundler-audit", "~> 0.9"
# Pinned below 0.16 deliberately: mutant/mutant-rspec 0.16.0 raised their
# required Ruby to >= 3.3, but this project's CI matrix and
# required_ruby_version still support 3.2. 0.15.1 is the latest release
# that supports 3.2. Revisit this pin if/when 3.2 support is dropped.
gem "mutant", "~> 0.15.1", require: false
gem "mutant-rspec", "~> 0.15.1", require: false
# Only for the Sinatra example's spec (spec/examples), which drives
# examples/sinatra/app.rb through Rack::Test.
gem "rack-test", "~> 2.3", require: false
gem "rake", "~> 13.0"
gem "rspec", "~> 3.13"
gem "rubocop", "~> 1.90"
gem "rubocop-performance", "~> 1.24"
gem "rubocop-rspec", "~> 3.6"
gem "simplecov", "~> 1.0", require: false
gem "simplecov-cobertura", "~> 4.0", require: false
gem "sinatra", "~> 4.2", require: false
gem "sqlite3", "~> 2.10", require: false
gem "webmock", "~> 3.25", require: false
