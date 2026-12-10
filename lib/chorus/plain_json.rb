# frozen_string_literal: true

require "json"

module Chorus
  # @api private
  #
  # JSON for an object whose `to_h` holds plain values: Chorus::Usage, its
  # Calls and the Chorus::Event classes. Without it, a `Data` object's
  # `to_json` is its `inspect` string, as a JSON string (#135).
  module PlainJSON
    # @return [String] `to_h` as JSON
    def to_json(*)
      to_h.to_json(*)
    end

    # @return [Hash] `to_h`, which ActiveSupport's JSON encoding (as in
    #   Rails' `render json:`) uses rather than this object's instance
    #   variables
    def as_json(*) = to_h
  end
end
