# frozen_string_literal: true

# A Canadian SIN is 9 digits, printed 3-3-3 with spaces or dashes. Stripe takes the digits only.
# Browser copy: app/javascript/utils/canadaSin.ts.
module Compliance
  module CanadaSin
    DIGIT_COUNT = 9
    PATTERN = /\A(?:\d{9}|\d{3}-\d{3}-\d{3}|\d{3} \d{3} \d{3})\z/
    # [[:space:]] plus U+FEFF, the same set as the browser's /[\s\u0085]/.
    WHITESPACE = /[[:space:]\uFEFF]/

    # Separators are dropped only from the printed grouping, so a malformed value keeps them and
    # still fails valid? instead of collapsing into 9 digits.
    def self.normalize(value)
      stripped = value.to_s.gsub(WHITESPACE, "")
      PATTERN.match?(stripped) ? stripped.delete("-") : stripped
    end

    def self.valid?(value)
      PATTERN.match?(value.to_s.gsub(WHITESPACE, ""))
    end

    ERROR_MESSAGE = "Your Social Insurance Number must be exactly #{DIGIT_COUNT} digits " \
                    "(for example, 123-456-789). Spaces and dashes are optional, but every digit has to be there."
  end
end
