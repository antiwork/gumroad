# frozen_string_literal: true

# A username its seller has moved on from. The name stays with its seller, who can take it back.
class UsernameRedirect < ApplicationRecord
  MAX_PER_SELLER = 10

  belongs_to :seller, class_name: "User"

  validates :username, presence: true, uniqueness: { case_sensitive: false }

  # An account with nothing to link to gives its old name up.
  def self.kept_for?(seller)
    seller.links.visible.exists? || seller.installments.alive.exists?
  end

  def self.record!(seller:, username:)
    return unless kept_for?(seller)

    find_or_initialize_by(username:).update!(seller:)
    where(seller:).order(updated_at: :desc, id: :desc).offset(MAX_PER_SELLER).destroy_all
  end

  def self.find_seller(username)
    seller = find_by(username: username.to_s.tr("-", "_"))&.seller
    seller if seller&.account_active?
  end
end
