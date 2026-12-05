# frozen_string_literal: true

# Emails a seller the moment the lower high-volume fee is switched on for their account while they
# are already past $20,000 for the month. Support turns the fee on by hand with
# `Feature.activate_user(:high_volume_seller_fee, user)`, and Sahil asked for the email at that
# moment (gumroad-private#4931: "We should email them when they qualify and are put on"). The
# eligibility refresh covers the other order, a seller who qualifies while already on; both paths
# meet in HighVolumeFeeEnabledNotifier, whose month marker makes whichever runs second a no-op.
#
# A flag change must never fail because a notice could not be queued, so a raise here is reported
# and swallowed: the seller is still on, and the miss shows up in Sentry.
module Flipper
  module HighVolumeFeeEnrollNotifier
    FEATURE_NAME = "high_volume_seller_fee"

    def enable(thing = true)
      result = super
      notify_enrolled_seller(thing)
      result
    end

    private
      # Runs after the flag is on, never before: the notifier reads the live flag, and a seller
      # whose row caches nothing for this month is left to the eligibility refresh, which sends
      # this same email when their sales cross the threshold.
      def notify_enrolled_seller(thing)
        return unless name.to_s == FEATURE_NAME

        seller = ActorResolution.seller_for(thing)
        return if seller.nil?

        HighVolumeFeeEnabledNotifier.notify_if_ready(seller)
      rescue => e
        ErrorNotifier.notify(e, user_id: seller&.id,
                                action_required: "High-volume fee notice email did not send after the flag was enabled.")
      end
  end
end

Flipper::Feature.prepend(Flipper::HighVolumeFeeEnrollNotifier)
