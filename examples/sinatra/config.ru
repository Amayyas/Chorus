# frozen_string_literal: true

require_relative "app"

# App-wide settings, once at boot. In Rails this block would go in
# config/initializers/chorus.rb. Every setting is optional; see the
# Configuration section of the main README.
Chorus.configure do |config|
  # Someone is waiting on each request, so trade some depth for speed.
  config.effort = "low"

  # Save conversations as JSON Lines files, so they survive restarts and
  # every Puma worker (`puma -w`) sees them.
  config.store = Chorus::Stores::FileStore.new(ENV.fetch("CHORUS_CONVERSATIONS_DIR", "conversations"))
end

run ChorusChat.new
