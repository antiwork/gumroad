# frozen_string_literal: true

# The monthly email a dormant seller gets instead of the Monday weekly update (gp#5666).
#
# SellerUpdatesWorker mails a seller only when the week holds a sale or a new follower, so a seller
# who went quiet hears nothing from us at all (gp#5125, section 4). This is the variant that speaks
# to them: the real size of the audience they still have, when they last sold, and a way back in.
#
# It sends the mail and nothing else. Gumroad never mails a seller's audience on the seller's
# behalf, so no draft, no post and no offer code is created here: the mail and the dashboard card
# only open the composer.
class RelaunchDormantUpdateService
  FEATURE = :relaunch
  KIND = LifecycleEmailDelivery::DORMANT_UPDATE

  Result = Struct.new(:sent, :reason, keyword_init: true) do
    def sent? = sent
  end

  # The nightly row is what says a seller is dormant, and the flag is what says the program reaches
  # them: Feature.active?(:relaunch, seller) reads the frozen relaunch holdout coin, so a holdout
  # seller and a seller the nightly pass never froze a coin for both get no mail.
  def self.dormant_row_for(seller)
    SellerLifecycleDaily.relaunchable.find_by(user_id: seller.id)
  end

  # The nightly row can be a day old, so the account's standing is read again here: a seller we
  # suspended or flagged since then must not be invited to relaunch what we took down (gp#7220).
  def self.in_good_standing?(seller)
    seller.account_active? && !seller.flagged?
  end

  def self.reachable_row_for(seller)
    return unless in_good_standing?(seller)

    dormant_row_for(seller)&.then { _1 if _1.send_eligible? && _1.reachable_audience_count.to_i.positive? }
  end

  def self.call(seller, now: Time.current)
    new(seller, now:).call
  end

  attr_reader :seller, :now

  def initialize(seller, now: Time.current)
    @seller = seller
    @now = now
  end

  def call
    return Result.new(sent: false, reason: :not_in_good_standing) unless self.class.in_good_standing?(seller)
    return Result.new(sent: false, reason: :not_dormant) unless row
    return Result.new(sent: false, reason: :feature_off) unless Feature.active?(FEATURE, seller)
    return Result.new(sent: false, reason: :opted_out) unless opted_in?
    return Result.new(sent: false, reason: :no_audience) unless row.reachable_audience_count.to_i.positive?
    return Result.new(sent: false, reason: :too_soon) if LifecycleEmailDelivery.sent_within?(user_id: seller.id, kind: KIND, now:)
    return Result.new(sent: false, reason: :cycle_capped) if cycle_capped?
    return Result.new(sent: false, reason: :already_sent) unless LifecycleEmailDelivery.record!(
      user_id: seller.id, kind: KIND, now:, cycle_anchor_at: row.last_sale_at
    )

    ContactingCreatorMailer.relaunch_dormant_update(seller.id, now:).deliver_later(queue: "low")
    Result.new(sent: true)
  end

  private
    def row
      @row ||= self.class.dormant_row_for(seller)
    end

    # form_email is the address a seller chose for mail from us and the one the mailer reads; a
    # blank or malformed one means we have nowhere to write. announcement_notification_enabled is
    # the weekly update's own gate, and weekly_notification is what the link in this mail sets, so a
    # seller who unsubscribes from the Monday update is not mailed by its monthly variant either.
    def opted_in?
      seller.form_email.present? &&
        EmailFormatValidator.valid?(seller.form_email) &&
        seller.announcement_notification_enabled &&
        seller.weekly_notification
    end

    def cycle_capped?
      LifecycleEmailDelivery.count_in_cycle(
        user_id: seller.id, kind: KIND, cycle_anchor_at: row.last_sale_at
      ) >= LifecycleEmailDelivery::PER_CYCLE_CAP
    end
end
