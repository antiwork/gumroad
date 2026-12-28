# frozen_string_literal: true

# Lulu prints a book when a copy is sold, and mails it to the buyer: https://api.lulu.com/docs/
module Lulu
  # Its own flag, because a seller who prints and mails copies on their own has only the printed editions one.
  FEATURE = :lulu_printing

  def self.enabled_for?(product)
    BaseVariant.printed_editions_allowed?(product) && Feature.active?(FEATURE, product.user)
  end
end
