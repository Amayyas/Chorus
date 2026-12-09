# frozen_string_literal: true

module Chorus
  # @api private
  #
  # Whether a method takes a keyword, so Chorus can pass an option only to
  # objects that accept it (custom agents and routers).
  module Keywords
    TYPES = %i[key keyreq].freeze

    # @param method [Method]
    # @param keyword [Symbol]
    # @return [Boolean] true if it names the keyword or takes `**options`
    def self.accepted?(method, keyword)
      method.parameters.any? { |type, name| type == :keyrest || (name == keyword && TYPES.include?(type)) }
    end
  end
end
