# frozen_string_literal: true

# The fixed prefix lets secret scanners recognize a Gumroad API token that was committed or published by mistake.
# Tokens issued before the prefix existed keep working: lookup compares the whole string.
class OauthAccessTokenGenerator
  PREFIX = "gumroad_at_"

  def self.generate(_attributes = {})
    "#{PREFIX}#{SecureRandom.alphanumeric(43)}"
  end
end
