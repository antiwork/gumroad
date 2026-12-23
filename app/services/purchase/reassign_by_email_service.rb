# frozen_string_literal: true

class Purchase::ReassignByEmailService
  # Maximum number of distinct payment cards (by last-4) a single from_email batch
  # may span before the reassignment is treated as a possible harvesting attempt
  # and routed to manual review. 4+ distinct cards trips the guard. Payment methods
  # the destination has already paid with are evidence of one person, so they do
  # not count.
  MAX_DISTINCT_CARDS = 3

  Result = Struct.new(:success, :reassigned_purchase_ids, :error_message, :reason, keyword_init: true) do
    def success? = success
    def count = reassigned_purchase_ids.size
  end

  def initialize(from_email:, to_email:, confirmed_override: false)
    @from_email = from_email
    @to_email = to_email
    @confirmed_override = confirmed_override
    @undo_record = { purchases: [], subscriptions: [], gifts: [] }
  end

  # Every row this move changed, with the owner it had before. Filled in as rows are
  # saved, so it is also right when the move stops halfway. It holds no email
  # addresses: a purchase's previous email is in its versions.
  def undo_record
    @undo_record.compact_blank
  end

  def perform
    if @from_email.blank? || @to_email.blank?
      return Result.new(success: false, reassigned_purchase_ids: [], reason: :missing_params, error_message: "Both 'from' and 'to' email addresses are required")
    end

    if @from_email.to_s.casecmp(@to_email.to_s).zero?
      return Result.new(success: false, reassigned_purchase_ids: [], reason: :no_changes, error_message: "from and to emails are the same")
    end

    purchases = Purchase.where(email: @from_email).includes(subscription: :original_purchase).to_a
    if purchases.empty?
      return Result.new(success: false, reassigned_purchase_ids: [], reason: :not_found, error_message: "No purchases found for email: #{@from_email}")
    end

    purchase_id_set = purchases.map(&:id).to_set

    # Unmatched originals swept along with a recurring charge count toward the
    # fingerprint guard; a third party's original (gift sender) stays put and does not.
    mutable_purchases = purchases.dup
    mutable_purchase_id_set = purchase_id_set.dup
    sweepable_original_purchase_ids = Set.new
    purchases.each do |purchase|
      next unless purchase.subscription.present? && !purchase.is_original_subscription_purchase?

      original_purchase = purchase.original_purchase
      next if original_purchase.blank? || mutable_purchase_id_set.include?(original_purchase.id)

      unless same_requester?(original_purchase, purchase)
        # A gift the requester received legitimately sits behind someone else's original.
        # Anything else would move the subscription while its original stays with a
        # third address, so stop before mutating anything.
        next if recipient_gift(purchase.subscription).present?

        return Result.new(success: false, reassigned_purchase_ids: [], reason: :ambiguous_ownership, error_message: "A subscription's original purchase could not be matched to this email and requires manual review")
      end

      mutable_purchases << original_purchase
      mutable_purchase_id_set.add(original_purchase.id)
      sweepable_original_purchase_ids.add(original_purchase.id)
    end

    if mutable_purchases.any?(&:is_reassignment_locked?)
      return Result.new(success: false, reassigned_purchase_ids: [], reason: :locked, error_message: "One or more purchases are under review and cannot be reassigned")
    end

    if !@confirmed_override && too_many_payment_methods?(mutable_purchases)
      return Result.new(success: false, reassigned_purchase_ids: [], reason: :fingerprint_anomaly, error_message: "This reassignment spans an unusual number of distinct payment methods and requires manual review")
    end

    target_user = User.alive.by_email(@to_email).first
    reassigned_purchase_ids = []
    pending_original_ids = sweepable_original_purchase_ids.dup
    moved_original_ids = Set.new

    purchases.each do |purchase|
      previous_owner = purchase_owner(purchase)
      purchase.email = @to_email
      # A purchase hidden from the old account's library (is_deleted_by_buyer)
      # stays hidden after the move, so the buyer's new library looks empty.
      # Transferring the library means the buyer wants these purchases visible
      # again, so clear the flag as part of the reassignment.
      purchase.is_deleted_by_buyer = false

      transfer_subscription = purchase.subscription.present?
      if transfer_subscription && !purchase.is_original_subscription_purchase?
        original_purchase = purchase.original_purchase
        if pending_original_ids.delete?(original_purchase.id)
          attributes = { email: @to_email, purchaser_id: target_user&.id, is_deleted_by_buyer: false }
          if save_purchase_move(original_purchase, purchase_owner(original_purchase), attributes)
            moved_original_ids.add(original_purchase.id)
            reassigned_purchase_ids << original_purchase.id if original_purchase.saved_changes?
          end
        end

        # Several recurring rows can share one original: the subscription follows a swept
        # original only once it actually moved, and a matched original moves it from its own row.
        if sweepable_original_purchase_ids.include?(original_purchase.id)
          transfer_subscription = moved_original_ids.include?(original_purchase.id)
        elsif purchase_id_set.include?(original_purchase.id)
          transfer_subscription = false
        end
      end

      purchase.purchaser_id = target_user&.id

      if save_purchase_move(purchase, previous_owner)
        reassigned_purchase_ids << purchase.id
        move_subscription(purchase, target_user) if transfer_subscription
      end
    end

    if reassigned_purchase_ids.empty?
      return Result.new(success: false, reassigned_purchase_ids: [], reason: :no_changes, error_message: "No purchases were reassigned")
    end

    CustomerMailer.grouped_receipt(reassigned_purchase_ids).deliver_later(queue: "critical")

    Result.new(success: true, reassigned_purchase_ids: reassigned_purchase_ids, reason: nil, error_message: nil)
  end

  private
    # A failing after_commit can raise before save returns. Record the move inside
    # its transaction and remove it only if the database rolls it back.
    def record_move(transaction, kind, entry)
      @undo_record[kind] << entry
      transaction.after_rollback { @undo_record[kind].delete(entry) }
    end

    def save_purchase_move(purchase, previous_owner, attributes = nil)
      Purchase.transaction(requires_new: true) do |transaction|
        saved = attributes ? purchase.update(attributes) : purchase.save
        raise ActiveRecord::Rollback unless saved

        record_move(transaction, :purchases, previous_owner) if purchase.saved_changes?
        # The bundle save can also claim a member already addressed to the destination.
        purchase.attached_bundle_members&.each do |member|
          record_move(transaction, :purchases, purchase_owner(member).merge(purchaser_id: nil))
        end
        true
      end
    end

    def purchase_owner(purchase)
      { id: purchase.id, purchaser_id: purchase.purchaser_id, is_deleted_by_buyer: purchase.is_deleted_by_buyer? }
    end

    # A gift sender's original sits behind the giftee's membership with a different
    # email and card, so only sweep an unmatched original owned by the same requester.
    def same_requester?(original_purchase, purchase)
      return true if original_purchase.email.to_s.casecmp?(@from_email.to_s)

      purchase.purchaser_id.present? && original_purchase.purchaser_id == purchase.purchaser_id
    end

    # The gift behind a membership the requester received, or nil. Plan changes replace
    # original_purchase with a copy that never carries the gift flag, so the gift (and
    # Subscription#email) hang off true_original_purchase.
    def recipient_gift(subscription)
      @recipient_gifts ||= {}
      @recipient_gifts.fetch(subscription.id) do
        true_original = subscription.true_original_purchase
        gift = true_original.gift_given if true_original&.is_gift_sender_purchase?
        @recipient_gifts[subscription.id] = gift.present? && gift.giftee_email.to_s.casecmp?(@from_email.to_s) ? gift : nil
      end
    end

    # A giftee without a destination account is reached only through gift.giftee_email,
    # so the subscription and that pointer move together or not at all.
    def move_subscription(purchase, target_user)
      subscription = purchase.subscription
      return if @moved_subscription_ids&.include?(subscription.id)

      gift = recipient_gift(subscription)
      previous_user_id = subscription.user_id
      moved = Subscription.transaction(requires_new: true) do |transaction|
        raise ActiveRecord::Rollback if gift.present? && !gift.update(giftee_email: @to_email)
        raise ActiveRecord::Rollback unless subscription.update(user: target_user)

        if previous_user_id != subscription.user_id
          record_move(transaction, :subscriptions, { id: subscription.id, user_id: previous_user_id })
        end
        # The source purchase history identifies the recipient without retaining a second email.
        record_move(transaction, :gifts, { id: gift.id, source_purchase_id: purchase.id }) if gift.present?
        true
      end
      (@moved_subscription_ids ||= Set.new) << subscription.id if moved
    end

    def too_many_payment_methods?(purchases)
      by_fingerprint = purchases.group_by { |purchase| payment_fingerprint(purchase) }.except(nil)
      return false if by_fingerprint.size <= MAX_DISTINCT_CARDS

      known = destination_payment_identities
      unproven_count = by_fingerprint.values.count do |group|
        group.any? { |purchase| !known.include?(payment_identity(purchase)) }
      end
      unproven_count > MAX_DISTINCT_CARDS
    end

    # Payment methods the destination used on its own paid, undisputed purchases.
    # Purchases that arrived from another email are left out: otherwise a harvester
    # could move a few cards at a time and use each batch to vouch for the next.
    def destination_payment_identities
      Purchase.where(email: @to_email).paid.not_chargedback.includes(:versions).find_each.lazy
        .reject { |purchase| moved_from_another_email?(purchase) }
        .filter_map { |purchase| payment_identity(purchase) }
        .to_set
    end

    def moved_from_another_email?(purchase)
      purchase.versions.any? do |version|
        next false if version.event != "update" || version.object_changes.blank?

        previous_email, new_email = PaperTrail.serializer.load(version.object_changes)["email"]
        previous_email.present? && !previous_email.casecmp?(new_email.to_s)
      end
    end

    # A method label such as "UPI" or a card's last four digits can match unrelated buyers.
    def payment_identity(purchase)
      visual = purchase.card_visual.to_s.strip
      return if visual.blank? || visual.match?(/[\r\n]/)

      if purchase.card_type == CardType::PAYPAL
        "paypal:#{visual.downcase}" if EmailFormatValidator.valid?(visual)
      elsif ChargeableVisual.is_cc_visual(visual) && purchase.stripe_fingerprint.present?
        "card:#{purchase.stripe_fingerprint}"
      end
    end

    # Returns a normalized, distinct payment-method signal for a purchase.
    # Card purchases collapse to the card's last 4 digits; non-card processors
    # (e.g. PayPal) store an email or other token in card_visual, so fall back to
    # the normalized full visual rather than silently dropping it.
    def payment_fingerprint(purchase)
      visual = purchase.card_visual.to_s.strip
      return nil if visual.blank?
      return "other:#{visual.downcase}" if visual.match?(/[\r\n]/)

      if ChargeableVisual.is_cc_visual(visual)
        last_four = visual.gsub(/[^0-9]/, "")[-4..]
        return "card:#{last_four}" if last_four.present?
      end

      "other:#{visual.downcase}"
    end
end
