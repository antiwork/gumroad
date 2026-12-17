# frozen_string_literal: true

class AdminMailer < ApplicationMailer
  SUBJECT_PREFIX = ("[#{Rails.env}] " unless Rails.env.production?)

  default from: ADMIN_EMAIL
  default to: DEVELOPERS_EMAIL

  layout "layouts/email"

  def chargeback_notify(dispute_id)
    dispute = Dispute.find(dispute_id)
    @disputable = dispute.disputable
    @user = @disputable.seller

    subject = "#{SUBJECT_PREFIX}Chargeback for #{@disputable.formatted_disputed_amount} on #{@disputable.purchase_for_dispute_evidence.link.name}"
    subject += " and #{@disputable.disputed_purchases.count - 1} other products" if @disputable.multiple_purchases?

    mail subject:,
         to: RISK_EMAIL
  end

  def failed_payout_bank_update(user_id, hold_id)
    # A replica can miss the new receipt. Later edits to the same hold never queue another email.
    external_id = ApplicationRecord.connected_to(role: :writing) do
      user = User.find_by(id: user_id)
      hold = user&.repeated_failed_payouts_hold
      user.external_id if hold && hold.id == hold_id && user.bank_update_review_for(hold)
    end
    return unless external_id

    mail to: RISK_EMAIL,
         subject: "#{SUBJECT_PREFIX}Bank update during a failed payout hold for #{external_id}",
         body: "User #{external_id} saved bank details while payouts were paused after repeated failures. " \
               "Check the latest bank, processor sync, ownership, risk status and any prior decision. " \
               "This request does not authorize resuming payouts."
  end

  def low_balance_notify(user_id, last_refunded_purchase_id)
    @user = User.find(user_id)
    @purchase = Purchase.find(last_refunded_purchase_id)
    @product = @purchase.link

    mail subject: "#{SUBJECT_PREFIX}Low balance for creator - #{@user.name} (#{@user.balance_formatted})",
         to: RISK_EMAIL
  end
end
