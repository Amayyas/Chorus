# frozen_string_literal: true

require_relative "keywords"

module Chorus
  # @api private
  #
  # Gathers the sources an answer cites (ADR 0023) into `sources:`, as
  # `{url:, title:, agent:}` Hashes.
  module Sources
    # @param agent [#call] an agent object
    # @param agent_name [Symbol]
    # @param sources [Array<Hash>] where its cited sources go
    # @return [Hash] `on_source:` for its `call`, or nothing if its `call`
    #   doesn't take it
    def self.options(agent, agent_name, sources)
      return {} unless Keywords.accepted?(agent.method(:call), :on_source)

      { on_source: ->(url, title) { sources << { url: url, title: title, agent: agent_name } } }
    end

    # @param sources [Array<Hash>]
    # @return [Array<Hash>] the first of each URL
    def self.unique(sources)
      sources.uniq { |source| source[:url] }
    end
  end
end
