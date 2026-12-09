# frozen_string_literal: true

# Parses a date that a client sent as a param, without letting its exception reach the controller.
#
# `Date.parse` raises two classes on user input: a malformed string (`garbage`, `2026-02-30`)
# raises `Date::Error`, which is an `ArgumentError`, while a nested or repeated param
# (`start_time[a]=1`, `start_time[]=1`) arrives as `ActionController::Parameters` or `Array` and
# raises a `TypeError`. Both used to reach the error page as a 500 on the caller's own session.
module DateParamParsing
  class << self
    # The parsed Date, or nil when the value is absent, blank, or not a date at all. A caller that
    # has to tell "absent" from "invalid" tests the raw param's presence itself.
    def parse(value)
      return value if value.is_a?(Date)
      return nil unless value.is_a?(String)
      return nil if value.blank?

      Date.parse(value)
    rescue ArgumentError
      nil
    end

    # Same, for a value the caller has already validated: a filter that silently became nil here
    # would answer a request for one date range with every row there is, so this raises instead.
    def parse!(value)
      return nil if value.blank?

      parse(value) || raise(ArgumentError, "Invalid date: #{value.inspect}")
    end
  end
end
