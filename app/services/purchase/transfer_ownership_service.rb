# frozen_string_literal: true

# Moves purchases a buyer owns into another buyer's account, at the owner's request.
# Purchase::ReassignByEmailService is support's tool: it matches by email and keeps the saved card.
class Purchase::TransferOwnershipService
  # Purchases that only make sense together: a bundle with its products, a membership with its charges,
  # a commission's deposit with its final payment.
  Group = Struct.new(:purchases, :subscriptions, :name, :refusal_reason, keyword_init: true)
  Result = Struct.new(:moved, :skipped, keyword_init: true)

  def self.transferable_purchases(from, purchase_id: nil, purchased_before: nil)
    scope = from.purchases.for_library.not_rental_expired
    # "Everything" means what the Library shows; a product the buyer removed stays where it is.
    scope = purchase_id ? scope.where(id: purchase_id) : scope.not_is_deleted_by_buyer
    scope = scope.where(created_at: ..purchased_before) if purchased_before
    scope
  end

  def initialize(from:, to: nil)
    @from = from
    @to = to
  end

  # `purchases` can be moved again safely: rows that already changed hands are ignored.
  def perform(purchases)
    raise ArgumentError, "A different recipient is required" if @to.nil? || @to == @from

    result = Result.new(moved: [], skipped: [])
    seen_ids = Set.new
    purchases.find_each do |purchase|
      next if seen_ids.include?(purchase.id)

      group = group_for(purchase)
      seen_ids.merge(group.purchases.map(&:id))
      case move(group)
      when :moved then result.moved << group
      when :refused then result.skipped << group
      end
    rescue StandardError => e
      # One broken row must not keep the rest of a Library from moving. The group rolled back whole.
      ErrorNotifier.notify(e, context: { purchase_id: purchase.id, from_user_id: @from.id, to_user_id: @to.id })
      seen_ids << purchase.id
      result.skipped << Group.new(purchases: [purchase], subscriptions: [], name: purchase.link.name, refusal_reason: "Something went wrong. Please try again.")
    end
    record_notes(result.moved) if result.moved.any?
    result
  end

  # Why this purchase, with everything that has to move along with it, can't be transferred.
  def refusal_reason(purchase)
    refusal_reason_for(group_for(purchase))
  end

  def group_for(purchase)
    bundle = purchase.bundle_purchase
    root = bundle && owned?(bundle) ? bundle : purchase
    purchases = [root]
    purchases += root.product_purchases.select { owned?(_1) } if root.is_bundle_purchase?
    # The receipt of the final payment links to the deposit's files.
    purchases += purchases.filter_map(&:commission).flat_map { [_1.deposit_purchase, _1.completion_purchase] }.compact.select { owned?(_1) }

    subscriptions = purchases.filter_map(&:subscription).uniq
    charges = Purchase.where(subscription_id: subscriptions.map(&:id)).not_is_gift_sender_purchase.select { owned?(_1) }

    Group.new(purchases: (purchases + charges).uniq, subscriptions:, name: root.link.name)
  end

  private
    def move(group)
      ActiveRecord::Base.transaction do
        group.subscriptions.sort_by(&:id).each(&:lock!)
        group.purchases.sort_by(&:id).each(&:lock!)
        next :gone unless group.purchases.all? { owned?(_1) }
        group.refusal_reason = refusal_reason_for(group)
        next :refused if group.refusal_reason

        # Subscription#email falls back to the purchases, so the ownership check has to run before they change.
        group.subscriptions.each { move_subscription(_1) }
        group.purchases.each { move_purchase(_1) }
        :moved
      end
    end

    def owned?(purchase)
      purchase.purchaser_id == @from.id || (purchase.purchaser_id.nil? && sender_email?(purchase.email))
    end

    def sender_email?(email)
      email.present? && email.casecmp?(@from.email.to_s)
    end

    def refusal_reason_for(group)
      group.purchases.each do |purchase|
        return "This purchase is under review and can't be transferred. Please contact support for help." if purchase.is_reassignment_locked?
        return own_product_reason if purchase.link.user_id == @from.id
        return "You sell this product, so it can't be transferred to you." if @to && purchase.claim_by_seller?(@to)
        return "This pre-order can be transferred after it's released." if purchase.preorder_authorization_successful?
        return "This commission can be transferred after it's completed." if purchase.is_commission_deposit_purchase? && purchase.commission&.is_in_progress?
      end

      group.subscriptions.filter_map { subscription_refusal_reason(_1) }.first
    end

    def subscription_refusal_reason(subscription)
      return "This product is billed to a different account, so it can't be transferred." unless owns_subscription?(subscription)
      return if subscription.deactivated_at.present?
      return "This product can be transferred after its installments are paid." if subscription.is_installment_plan? && !subscription.charges_completed?
      return "A payment for this membership is in progress. Please try again in a few minutes." if subscription.has_a_charge_in_progress?

      # The recipient's saved card would be charged at once for a period they never agreed to pay for.
      failed_payment_reason if subscription.pending_failure?
    end

    # The sender reads a reason before sending (no @to yet), the recipient on the accept page.
    def own_product_reason
      return "The sender sells this product, so their copy can't be transferred." if @to

      "You sell this product, so your own copy can't be transferred."
    end

    def failed_payment_reason
      return "The last payment for this membership failed. Ask the sender to update their payment method, then accept again." if @to

      "The last payment for this membership failed. Update your payment method, then transfer it."
    end

    def owns_subscription?(subscription)
      return false unless subscription.user_id ? subscription.user_id == @from.id : sender_email?(subscription.email)

      # Manage links are also mailed to the first purchase's address. A gift's first purchase stays the gifter's.
      subscription.gift? || subscription.original_purchase.nil? || owned?(subscription.original_purchase)
    end

    def move_subscription(subscription)
      gift = subscription.true_original_purchase.gift_given if subscription.gift?
      gift&.update_columns(giftee_email: @to.email, updated_at: Time.current)

      # The sender's card and its mandate were authorized by the sender, so they never follow the membership.
      subscription.update!(
        user: @to,
        is_transferred: true,
        credit_card: nil,
        stripe_mandate_id: nil,
        renewal_disabled_due_to_indian_card_mandate: false,
        indian_card_mandate_requires_reauthorization: false,
      )
      # Invalidates manage links already emailed to the sender.
      subscription.refresh_token
      replace_links(UrlRedirect.where(subscription_id: subscription.id))
    end

    def move_purchase(purchase)
      opted_out = Purchase.where(email: @to.email, seller_id: purchase.seller_id, can_contact: false).exists?
      purchase.assign_attributes(
        purchaser: @to,
        # Even when the sender bought with another address: receipts, updates and manage links go to this one.
        email: @to.email,
        library_transferred_at: Time.current.iso8601,
        is_deleted_by_buyer: false,
        # Whether the seller may email them is the recipient's choice, not the sender's.
        can_contact: !opted_out,
        can_contact_reason: (Purchase::CAN_CONTACT_REASON_INHERITED if opted_out)
      )
      # Older successful rows with incomplete charge fields fail validations unrelated to ownership.
      purchase.save!(validate: false)

      purchase.gift_received&.update_columns(giftee_email: @to.email, updated_at: Time.current)
      purchase.preorder.update!(purchaser: @to) if purchase.preorder&.purchaser_id == @from.id
      replace_links(UrlRedirect.where(purchase_id: purchase.id))
    end

    # The sender has the old download links.
    def replace_links(url_redirects)
      url_redirects.find_each { _1.update!(token: UrlRedirect.generate_new_token) }
    end

    def record_notes(groups)
      summary = "Library transfer from user #{@from.id} to user #{@to.id}. " \
                "Purchases: #{groups.flat_map(&:purchases).map(&:id).join(", ")}. " \
                "Subscriptions: #{groups.flat_map(&:subscriptions).map(&:id).join(", ").presence || "none"}."
      [@from, @to].each do |user|
        user.comments.create!(
          author_id: GUMROAD_ADMIN_ID,
          comment_type: Comment::COMMENT_TYPE_NOTE,
          content: summary.truncate(10_000)
        )
      end
    end
end
