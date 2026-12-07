# frozen_string_literal: true

require_relative "app"

# App-wide settings, once at boot. In Rails this block would go in
# config/initializers/chorus.rb. Every setting is optional; see the
# Configuration section of the main README.
Chorus.configure do |config|
  # Someone is waiting on each request, so trade some depth for speed.
  config.effort = "low"
end

run ChorusChat.new
