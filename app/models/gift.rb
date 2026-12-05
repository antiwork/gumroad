# frozen_string_literal: true

class Gift < ApplicationRecord
  include FlagShihTzu

  stripped_fields :gifter_email, :giftee_email

  belongs_to :gifter_purchase, class_name: "Purchase", optional: true
  belongs_to :giftee_purchase, class_name: "Purchase", optional: true
  belongs_to :link, optional: true

  validates :giftee_email, presence: true, email_format: true
  validates :gifter_email, presence: true, email_format: true

  has_flags 1 => :is_recipient_hidden,
            2 => :is_gifter_hidden

  state_machine(:state, initial: :in_progress) do
    before_transition in_progress: :successful, do: :everything_successful?
    event :mark_successful do
      transition in_progress: :successful
    end
    event :mark_failed do
      transition in_progress: :failed
    end
  end

  scope :successful, -> { where(state: "successful") }

  # Both legs have to be done for a gift to be successful, whatever state the row carries.
  def everything_successful?
    gifter_purchase.present? && giftee_purchase.present? && gifter_purchase.successful? && giftee_purchase.gift_receiver_purchase_successful?
  end

  # Promotes an in_progress gift whose own legs are already done; a no-op otherwise, including when
  # a leg is still missing. Callers that build a Gift row from another row's attributes (a bundle's
  # product-level gifts) need this: the copied state is the OTHER row's state at that moment.
  def settle_from_legs!
    mark_successful! if in_progress? && everything_successful?
  end
end
