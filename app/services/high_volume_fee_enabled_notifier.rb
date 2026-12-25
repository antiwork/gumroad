# frozen_string_literal: true

# Tells a seller their account is now on the lower high-volume fee (5% + $0.50 once paid sales
# reach $20,000 in a calendar month, or $100,000 in a calendar year). Sahil asked for this notice
# at the moment the rate goes on (gumroad-private#4931: "We should email them when they qualify and
# are put on").
#
# Two events can put a seller who already qualifies on the rate, and neither is rare: support
# turns `:high_volume_seller_fee` on by hand when a seller asks, and the eligibility refresh lands
# after a sale crosses the threshold. Both come here, and the seller's month marker makes
# whichever runs second a no-op, so a seller is told once a month rather than once per event.
#
# A seller on the annual rate gets the annual notice, once a year. The monthly notice says the fee
# goes back up on the 1st, which is not true for them.
class HighVolumeFeeEnabledNotifier
  def self.notify_if_ready(seller)
    return false if seller.nil?
    return false unless seller.account_active?
    return false unless seller.high_volume_seller_fee?
    return false unless seller.claim_high_volume_fee_notice!

    if seller.annual_high_volume_seller_fee?
      ContactingCreatorMailer.annual_high_volume_fee_enabled(seller.id).deliver_later(queue: "low")
    else
      ContactingCreatorMailer.high_volume_fee_enabled(seller.id).deliver_later(queue: "low")
    end
    true
  rescue => e
    # The claim is spent but nothing was queued, so give it back: a later event can still tell the
    # seller. The claim is this attr's own json_data key, which the writer merges per key.
    begin
      seller&.release_high_volume_fee_notice_claim!
    rescue => release_error
      ErrorNotifier.notify(release_error, user_id: seller&.id,
                                          action_required: "High-volume fee notice claim could not be released.")
    end
    ErrorNotifier.notify(e, user_id: seller&.id,
                            action_required: "High-volume fee notice email was not queued.")
    false
  end
end
