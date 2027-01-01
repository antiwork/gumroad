# frozen_string_literal: true

class CustomerLowPriorityMailer < ApplicationMailer
  include CurrencyHelper
  helper PreorderHelper
  helper ProductsHelper
  include ActionView::Helpers::TextHelper
  default from: "Gumroad <noreply@#{CUSTOMERS_MAIL_DOMAIN}>"

  after_action :deliver_subscription_email, only: %i[subscription_autocancelled subscription_cancelled subscription_cancelled_by_seller
                                                     subscription_card_declined subscription_card_declined_warning
                                                     subscription_indian_card_mandate_invalid
                                                     subscription_charge_failed subscription_product_deleted subscription_renewal_reminder
                                                     subscription_charge_blocked_location
                                                     subscription_price_change_notification subscription_change_confirmation subscription_ended free_trial_expiring_soon
                                                     credit_card_expiring_membership subscription_early_fraud_warning_notification
                                                     subscription_giftee_added_card]

  layout "layouts/email"

  def deposit(payment_id)
    @payment = Payment.find(payment_id)
    @user = @payment.user
    email = @user.form_email
    return unless EmailFormatValidator.valid?(email)

    @payment_currency = @payment.currency
    @payment_display_amount = @payment.displayed_amount
    @credit_amount_cents = @payment.credit_amount_cents.to_i
    @paid_date = @payment.payout_period_end_date.strftime("%B %e, %Y")

    payment_revenue_by_link = @payment.revenue_by_link

    previous_payout = @user.payments.completed.where("created_at < ?", @payment.created_at).order(:payout_period_end_date).last
    payout_start_date = previous_payout&.payout_period_end_date.try(:next)
    payout_end_date = @payment.payout_period_end_date
    paypal_revenue_by_product = @user.paypal_revenue_by_product_for_duration(start_date: payout_start_date, end_date: payout_end_date)
    stripe_connect_revenue_by_product = @user.stripe_connect_revenue_by_product_for_duration(start_date: payout_start_date, end_date: payout_end_date)

    @revenue_by_link = if payment_revenue_by_link.present? && paypal_revenue_by_product.present?
      payment_revenue_by_link.merge!(paypal_revenue_by_product) { |_link_id, payment_revenue, paypal_revenue| payment_revenue + paypal_revenue }
    elsif payment_revenue_by_link.present?
      payment_revenue_by_link
    elsif paypal_revenue_by_product.present?
      paypal_revenue_by_product
    else
      nil
    end

    if stripe_connect_revenue_by_product.present?
      @revenue_by_link = if @revenue_by_link
        @revenue_by_link.merge!(stripe_connect_revenue_by_product) { |_link_id, payment_revenue, stripe_connect_revenue| payment_revenue + stripe_connect_revenue }
      else
        stripe_connect_revenue_by_product
      end
    end

    @revenue_by_link = @revenue_by_link.sort_by { |_link_id, revenue_cents| revenue_cents.to_i }.reverse if @revenue_by_link

    paypal_sales_data = @user.paypal_sales_data_for_duration(start_date: payout_start_date, end_date: payout_end_date)
    @paypal_payout_amount_cents = @user.paypal_payout_net_cents(paypal_sales_data)
    stripe_connect_sales_data = @user.stripe_connect_sales_data_for_duration(start_date: payout_start_date, end_date: payout_end_date)
    @stripe_connect_payout_amount_cents = @user.stripe_connect_payout_net_cents(stripe_connect_sales_data)

    @affiliate_credit_cents = @user.affiliate_credit_cents_for_balances(@payment.balances.pluck(:id))

    mail(
      from: from_email_address_with_name(@user.name, "noreply@#{CUSTOMERS_MAIL_DOMAIN}"),
      to: email,
      subject: "It's pay day!",
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @user, to: email)
    )
  end

  def subscription_autocancelled(subscription_id)
    @subscription = Subscription.find(subscription_id)
    @subject =
      if @subscription.is_installment_plan?
        "Your installment plan has been paused."
      else
        "Your subscription has been canceled."
      end
  end

  def subscription_cancelled(subscription_id)
    @subscription = Subscription.find(subscription_id)
    @subject = "Your subscription has been canceled."
  end

  def subscription_cancelled_by_seller(subscription_id)
    @subscription = Subscription.find(subscription_id)
    @subject =
      if @subscription.is_installment_plan?
        "Your installment plan has been canceled."
      else
        "Your subscription has been canceled."
      end
  end

  def subscription_card_declined(subscription_id)
    @subscription = Subscription.find(subscription_id)
    @declined = true
    @payment_method_is_upi = @subscription.credit_card_to_charge&.recurring_upi?
    @subject = @payment_method_is_upi ? "Your payment method needs attention." : "Your card was declined."
  end

  def subscription_card_declined_warning(subscription_id)
    @subscription = Subscription.find(subscription_id)
    @declined = true
    @payment_method_is_upi = @subscription.credit_card_to_charge&.recurring_upi?
    @subject = @payment_method_is_upi ? "Your payment method needs attention." : "Your card was declined."
  end

  def subscription_indian_card_mandate_invalid(subscription_id)
    @subscription = Subscription.find(subscription_id)
    @subject = "Update your payment method to keep automatic renewals active."
  end

  def subscription_charge_failed(subscription_id)
    @subscription = Subscription.find(subscription_id)
    @subject =
      if @subscription.is_installment_plan?
        "Your installment payment failed."
      else
        "Your recurring charge failed."
      end
  end

  def subscription_charge_blocked_location(subscription_id)
    @subscription = Subscription.find(subscription_id)
    # Marks the manage link as coming from a failure email, which is what makes the retry it invites
    # charge without sending this email again on every still-blocked attempt.
    @declined = true
    @subject =
      if @subscription.is_installment_plan?
        "Your installment payment could not be processed."
      else
        "Your membership could not be renewed."
      end
  end

  def subscription_product_deleted(subscription_id)
    @subscription = Subscription.find(subscription_id)
    @subject =
      if @subscription.is_installment_plan?
        "Your installment plan has been canceled."
      else
        "Your subscription has been canceled."
      end
  end

  def subscription_ended(subscription_id)
    @subscription = Subscription.find(subscription_id)
    @subject =
      if @subscription.is_installment_plan?
        "Your installment plan has been paid in full."
      else
        "Your subscription has ended."
      end
  end

  def subscription_renewal_reminder(subscription_id)
    @subscription = Subscription.find(subscription_id)
    @subject =
      if @subscription.is_installment_plan?
        "Upcoming installment payment reminder"
      else
        "Upcoming automatic membership renewal"
      end
    @date = @subscription.renews_at.strftime("%B %e, %Y")
    original_purchase = @subscription.original_purchase
    next_price_cents = @subscription.next_charge_price_cents(as_of: @subscription.renews_at)
    @price = original_purchase.format_displayed_price_cents(original_purchase.later_charge_cents_for(next_price_cents))
    @delivery_options = { reply_to: @subscription.seller.support_or_form_email }
  end

  def subscription_price_change_notification(subscription_id:, email: nil, new_price:)
    @subscription = Subscription.find(subscription_id)
    @email = email
    @subject = "Important changes to your membership"
    effective_date = @subscription.tier.subscription_price_change_effective_date
    @effective_date = effective_date.strftime("%B %e, %Y")
    @product = @subscription.link
    @message = @subscription.tier.subscription_price_change_message ||
      "The price of your membership to \"#{@product.name}\" " +
      (effective_date < Time.current.to_date ?
        "changed on #{@effective_date}.<br /><br />You will be charged the new price starting with your next billing period." :
        "is changing on #{@effective_date}.<br /><br />"
      ) + "You can modify or cancel your membership at any time."
    @next_payment_date = @subscription.end_time_of_subscription.strftime("%B %e, %Y")
    original_purchase = @subscription.original_purchase
    @previous_price = price_with_tax_note(original_purchase, @subscription.current_subscription_price_cents)
    @new_price = price_with_tax_note(original_purchase, new_price)
    @payment_method = original_purchase.card_type.present? && original_purchase.card_visual.present? ? "#{original_purchase.card_type.upcase} *#{original_purchase.card_visual.delete("*").delete(" ")}" : nil
    @seller_name = original_purchase.seller.display_name
    @delivery_options = { reply_to: @subscription.seller.support_or_form_email }
  end

  # Asks the member before a page that the seller's own site opened makes them pay more.
  def subscription_change_confirmation(subscription_id, requested:)
    @subscription = Subscription.find(subscription_id)
    @product = @subscription.link
    @restart = requested[:restart]
    @asked_to = if @restart
      "restart your membership"
    elsif requested[:keeps_plan]
      "keep your current plan"
    else
      "change your membership"
    end
    @subject = "Confirm that you want to #{@asked_to}"
    purchase = @subscription.original_purchase
    @current_price, @new_price = [@subscription.next_payment_terms, requested].map do |terms|
      terms.values_at(:price_cents, :regular_price_cents).uniq
        .map { |price_cents| price_with_tax_note(purchase, price_cents, recurrence: terms[:recurrence]) }
        .join(" until your discount ends, then ")
    end
    if @product.is_tiered_membership? && @product.tiers.alive.many?
      @tier_name = BaseVariant.find_by_external_id(requested[:option_id])&.name
      current_tier_name = @subscription.tier&.name
      @tier_name += " (you have #{current_tier_name} now)" if !@restart && @tier_name && current_tier_name && current_tier_name != @tier_name
    end
    if @product.is_multiseat_license?
      @seats = requested[:quantity].to_s
      @seats += " (you have #{purchase.quantity} now)" if !@restart && requested[:quantity].to_i != purchase.quantity
    end
    @seller_name = purchase.seller.display_name
    @manage_params = { option: requested[:option_id], recurrence: requested[:recurrence], quantity: requested[:quantity], price: requested[:price_cents] }.compact
    @delivery_options = { reply_to: @subscription.seller.support_or_form_email }
  end

  def sample_subscription_price_change_notification(user:, tier:, effective_date:, recurrence:, new_price:, custom_message: nil)
    @effective_date = effective_date.strftime("%B %e, %Y")
    @product = tier.link
    @message = custom_message || tier.subscription_price_change_message ||
      "The price of your membership to \"#{@product.name}\" " +
        (effective_date < Time.current.to_date ?
           "changed on #{@effective_date}.<br /><br />You will be charged the new price starting with your next billing period." :
           "is changing on #{@effective_date}.<br /><br />"
      ) + "You can modify or cancel your membership at any time."
    @next_payment_date = (effective_date + 4.days).to_date.strftime("%B %e, %Y")
    charge_occurrence_count = tier.link.duration_in_months.present? ? tier.link.duration_in_months / BasePrice::Recurrence.number_of_months_in_recurrence(recurrence) : nil
    @previous_price = formatted_price_in_currency_with_recurrence(new_price * 0.8, tier.link.price_currency_type, recurrence, charge_occurrence_count)
    @new_price = formatted_price_in_currency_with_recurrence(new_price, tier.link.price_currency_type, recurrence, charge_occurrence_count)
    @payment_method = "VISA *1234"
    seller = tier.link.user
    @seller_name = seller.display_name
    @edit_card_url = "#"

    mail to: user.email,
         subject: "Important changes to your membership",
         delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller:, to: user.email),
         reply_to: seller.support_or_form_email,
         template_name: "subscription_price_change_notification"
  end

  def subscription_early_fraud_warning_notification(purchase_id)
    @purchase = Purchase.find(purchase_id)
    @subscription = @purchase.subscription
    @product = @subscription.link
    @price = @subscription.original_purchase.formatted_total_price
    @purchase_date = @purchase.created_at.to_fs(:formatted_date_abbrev_month)

    @subject = "Regarding your recent purchase reported as fraud"
    @delivery_options = { reply_to: @subscription.seller.support_or_form_email }
  end

  def subscription_giftee_added_card(subscription_id)
    @subscription = Subscription.find(subscription_id)
    credit_card = @subscription.credit_card
    return if credit_card.nil?

    chargeable = @subscription.purchases.is_gift_receiver_purchase.first
    original_purchase = @subscription.original_purchase
    card_visual = "#{credit_card.card_type.upcase} *#{credit_card.visual.delete("*").delete(" ")}"

    @receipt_presenter = ReceiptPresenter.new(chargeable, for_email: true)
    @attributes = [
      { label: "Membership", value: original_purchase.formatted_total_price },
      { label: "First payment", value: @subscription.formatted_end_time_of_subscription },
      { label: "Payment method", value: card_visual }
    ]

    @subject = "You've added a payment method to your membership"
    @delivery_options = { reply_to: @subscription.seller.support_or_form_email }
  end

  def rental_expiring_soon(purchase_id, time_till_rental_expiration_in_seconds)
    purchase = Purchase.find(purchase_id)
    return unless EmailFormatValidator.valid?(purchase.email)

    url_redirect = purchase.url_redirect
    if time_till_rental_expiration_in_seconds > 1.day
      expires_in = pluralize(time_till_rental_expiration_in_seconds / 1.day, "day")
    else
      expires_in = pluralize(time_till_rental_expiration_in_seconds / 1.hour, "hour")
    end

    @subject = "Your rental will expire in #{expires_in}"
    @content = "<p>Hey there,</p><p>Your rental of #{purchase.link.name} will expire in #{expires_in}. After that, you'll have to rent the title again to watch it. Don't miss out!</p>".html_safe
    @watch_url = url_redirect.download_page_url

    mail(
      to: purchase.email,
      reply_to: "noreply@#{CUSTOMERS_MAIL_DOMAIN}",
      subject: @subject,
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: purchase.seller, to: purchase.email)
    )
  end

  def preorder_card_declined(preorder_id)
    @preorder = Preorder.find_by(id: preorder_id)
    @preorder_link = @preorder.preorder_link
    @product = @preorder_link.link
    authorization_purchase = @preorder.authorization_purchase
    return unless EmailFormatValidator.valid?(authorization_purchase.email)

    mail(
      to: authorization_purchase.email,
      from: "Gumroad <noreply@#{CUSTOMERS_MAIL_DOMAIN}>",
      reply_to: [@product.user.support_or_form_email, "Gumroad <noreply@#{CUSTOMERS_MAIL_DOMAIN}>"],
      subject: "Could not charge your credit card for #{@product.name}",
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @product.user, to: authorization_purchase.email)
    )
  end

  def preorder_cancelled(preorder_id)
    @preorder = Preorder.find_by(id: preorder_id)
    authorization_purchase = @preorder.authorization_purchase
    return unless EmailFormatValidator.valid?(authorization_purchase.email)

    mail(
      to: authorization_purchase.email,
      subject: "Your pre-order has been canceled.",
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @preorder.preorder_link.link.user, to: authorization_purchase.email)
    )
  end

  def order_shipped(shipment_id)
    @shipment = Shipment.find(shipment_id)
    @product = @shipment.purchase.link
    @tracking_link = @shipment.tracking_link_for_display
    mail_order_shipped(@shipment.purchase)
  end

  def printed_copy_shipped(lulu_print_job_id)
    # The link was saved right before this, and a replica may not have it yet.
    print_job = ApplicationRecord.connected_to(role: :writing) { LuluPrintJob.find(lulu_print_job_id) }
    @product = print_job.base_variant.owning_product
    @tracking_link = { label: "Track your package", url: print_job.tracking_url } if print_job.tracking_url
    mail_order_shipped(print_job.purchase)
  end

  # Sent after Risk::StrandedBuyerRecoveryService clears the blocks that were failing this buyer's
  # checkouts, so they know retrying is worth their time. Deliberately vague about the mechanism:
  # naming the systems involved helps nobody and reads as an accusation.
  def blocked_purchase_resolved(purchase_id)
    @purchase = Purchase.find(purchase_id)
    return unless EmailFormatValidator.valid?(@purchase.email)

    @product = @purchase.link

    mail(
      to: @purchase.email,
      subject: "Your payment issue has been resolved",
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @product&.user, to: @purchase.email)
    )
  end

  def chargeback_notice_to_customer(dispute_id)
    dispute = Dispute.find(dispute_id)
    @disputable = dispute.disputable

    mail(
      to: @disputable.purchase_for_dispute_evidence.email,
      subject: "Regarding your recent dispute.",
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @disputable.purchase_for_dispute_evidence.seller, to: @disputable.purchase_for_dispute_evidence.email)
    )
  end

  # Specific email that is sent in case this credit card is tied to a membership.
  # @param subscription_id [Integer]
  def credit_card_expiring_membership(subscription_id)
    @subscription = Subscription.find(subscription_id)
    credit_card = @subscription.credit_card
    @last_4_digits_of_credit_card = credit_card.last_four_digits
    @expiry_month_name = Date::MONTHNAMES[credit_card.expiry_month]
    @product = @subscription.link
    @subject = "Payment method for #{@product.name} is about to expire"
  end

  def free_trial_expiring_soon(subscription_id)
    @subscription = Subscription.find(subscription_id)
    @subject = "Your free trial is ending soon"
  end

  def bundle_content_updated(purchase_id)
    @purchase = Purchase.find(purchase_id)

    @product_name = @purchase.link.name
    @seller_name = @purchase.seller.name_or_username
    @title = "#{@seller_name} just added content to #{@product_name}"
    mail(
      to: @purchase.email,
      subject: @title,
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @purchase.seller, to: @purchase.email)
    )
  end

  def purchase_review_reminder(purchase_id)
    @purchase = Purchase.find(purchase_id)
    return if @purchase.product_review.present? || !@purchase.can_contact? || @purchase.purchaser&.opted_out_of_review_reminders?

    @product_name = @purchase.link.name
    @title = "Liked #{@product_name}? Give it a review!"
    @unsub_link = review_reminder_unsubscribe_url(@purchase.purchaser, @purchase.email, purchase: @purchase)
    @purchaser_name = @purchase.full_name.presence || @purchase.purchaser&.name&.presence
    @seller_message = @purchase.seller.review_reminder_message.presence
    @seller_name = @purchase.seller.name_or_username

    # For a bundle, the reminder is about reviewing the bundle itself. The bundle's
    # download page can't be used here because it redirects to the library, which has
    # no review UI. Link every bundle buyer (account-backed or guest) to the bundle's
    # product page with the purchase's external id and email digest appended: the page
    # verifies the digest server-side and shows the review form directly, so the link
    # works in any browser without a session and without a login wall.
    @review_url = if @purchase.is_bundle_purchase?
      "#{@purchase.link.long_url}?#{{ purchase_id: @purchase.external_id, purchase_email_digest: @purchase.email_digest }.to_query}"
    else
      @purchase.url_redirect&.download_page_url || @purchase.link.long_url
    end

    mail(
      to: @purchase.email,
      subject: @title,
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @purchase.seller, to: @purchase.email)
    )
  end

  def order_review_reminder(order_id)
    order = Order.find(order_id)
    purchaser = order.purchaser
    return if purchaser&.opted_out_of_review_reminders?

    # Re-checked at render time: the :low queue can lag behind a buyer unsubscribing, and for
    # a guest the purchaser opt-out above is always nil. No purchase_for_review_reminder
    # mapping — gift orders never reach this mailer (OrderReviewReminderJob routes them
    # per-purchase).
    reviewable = order.purchases.select { _1.eligible_for_review_reminder? }
    return if reviewable.empty?

    # Every recipient-shaped value comes from this one row. `order.purchases.first` can be a
    # purchase the reminder excludes, and its email can differ from the eligible rows' (support
    # reassignment rewrites a single purchase's email), so reading the address from it would mail
    # a buyer this reminder is not about while the unsubscribe link cleared someone else's row.
    # Orders whose eligible purchases no longer share one address are split per-purchase upstream.
    recipient_purchase = reviewable.first

    @title = "Liked your order? Leave some reviews!"
    @purchaser_name = recipient_purchase.full_name.presence || purchaser&.name&.presence
    @review_url = reviews_url
    # An order can mix sellers; one seller's note would read as if it spoke for the others.
    sellers = reviewable.map(&:seller).uniq
    @seller_message = sellers.one? ? sellers.first.review_reminder_message.presence : nil
    @seller_name = sellers.first.name_or_username
    email = purchaser&.email || recipient_purchase.email
    @unsub_link = review_reminder_unsubscribe_url(purchaser, email, purchase: recipient_purchase)

    mail(
      to: email,
      subject: @title,
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: recipient_purchase.seller, to: email)
    )
  end

  def wishlist_updated(wishlist_follower_id, product_count)
    @wishlist_follower = WishlistFollower.find(wishlist_follower_id)
    return if @wishlist_follower.deleted?

    @title = "#{@wishlist_follower.wishlist.user.name_or_username} recently added #{product_count == 1 ? "a new product" : "#{product_count} new products"} to their wishlist!"
    @footer_template = "customer_low_priority_mailer/wishlist_updated_footer"
    @wishlist_url = wishlist_url(@wishlist_follower.wishlist.url_slug, host: @wishlist_follower.wishlist.user.subdomain_with_protocol)
    @thumbnail_products = @wishlist_follower.wishlist.wishlist_products.alive.order(created_at: :desc).first(4).map(&:product)

    mail(
      to: @wishlist_follower.follower_user.email,
      subject: @title,
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @wishlist_follower.wishlist.user, to: @wishlist_follower.follower_user.email)
    )
  end

  def already_subscribed_checkout_attempt(subscription_id)
    @subscription = Subscription.find(subscription_id)
    @product = @subscription.link
    # The checkout error shown to the logged-out visitor promises that this email
    # contains a link to manage the subscription, so include a tokenized magic
    # link. `reusable_token` keeps the existing token when it is still valid and
    # only mints a new one when it is missing or expired — repeated duplicate
    # checkout attempts can queue several of these emails, and rotating the
    # token on every delivery would invalidate the links in earlier emails.
    @manage_url = manage_subscription_url(@subscription.external_id, token: @subscription.reusable_token)

    mail(
      to: @subscription.email,
      subject: "Someone tried to purchase a membership you already have",
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @subscription.seller, to: @subscription.email)
    )
  end

  # Replies go to the creator, who is the one deciding.
  def refund_request_received(refund_request_id)
    return unless load_refund_request(refund_request_id, status: "requested")
    # A late send would quote a date already gone; the escalation notice follows instead.
    return if @refund_request.escalation_deadline.past?

    @respond_by = @refund_request.escalation_deadline.strftime(PurchaseRefundRequest::DATE_FORMAT)
    @reason_copy = PurchaseRefundRequest::REASON_LABELS[@refund_request.reason]
    send_refund_request_email(
      subject: "Your refund request for #{@purchase.link.name} was sent to #{@seller_name}",
      reply_to: @purchase.seller.support_or_form_email
    )
  end

  # Replies go to support, who now owns the request.
  def refund_request_escalated(refund_request_id)
    return unless load_refund_request(refund_request_id, status: "escalated")

    send_refund_request_email(
      subject: "Gumroad support is reviewing your refund request for #{@purchase.link.name}",
      reply_to: ApplicationMailer::SUPPORT_EMAIL
    )
  end

  private
    def mail_order_shipped(purchase)
      return unless EmailFormatValidator.valid?(purchase.email)

      mail(
        to: purchase.email,
        reply_to: @product.user.support_or_form_email,
        subject: "Your order has shipped!",
        template_name: "order_shipped",
        delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @product.user, to: purchase.email)
      )
    end

    # Skips the send when the purchase was refunded or disputed before this delivered.
    def load_refund_request(refund_request_id, status:)
      # Queued right after the row changes, before a replica may have it.
      ApplicationRecord.connected_to(role: :writing) do
        @refund_request = PurchaseRefundRequest.find_by(id: refund_request_id)
        @purchase = @refund_request&.purchase
      end
      return false if @purchase.nil? || !EmailFormatValidator.valid?(@refund_request.email)
      return false unless PurchaseRefundRequest.flow_enabled?(@purchase)
      return false unless @refund_request.status == status

      @seller_name = @purchase.seller.name_or_username
      @page_link = PurchaseRefundRequest.page_link(@purchase)
      true
    end

    def send_refund_request_email(subject:, reply_to:)
      mail(
        to: @refund_request.email,
        reply_to:,
        subject:,
        delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @purchase.seller, to: @refund_request.email)
      )
    end

    # The token is a sessionless capability over the purchaser account's preference, so it may
    # only travel to that account's own address. A purchase can be claimed into a different
    # account (Users#add_purchase_to_library, UrlRedirects, support reassignment) while
    # `purchase.email` keeps pointing at whoever bought it, and that recipient must not be
    # handed the new owner's opt-out. When the two diverge, fall back to the session-gated
    # route: the link still works, it just makes the visitor prove who they are first.
    #
    # Guests have no User row to hold the preference at all, so they get the receipt footer's
    # purchase-scoped unsubscribe: broader (it clears `can_contact` for that purchase's seller,
    # and on a multi-seller order only that one) but sessionless and honoured by
    # `eligible_for_review_reminder?`.
    def review_reminder_unsubscribe_url(purchaser, recipient_email, purchase:)
      if purchaser.nil?
        return if purchase.nil?

        return unsubscribe_purchase_url(purchase.secure_external_id(scope: "unsubscribe"))
      end

      if purchaser.email.present? && recipient_email.present? && purchaser.email.casecmp?(recipient_email)
        user_unsubscribe_review_reminders_by_token_url(
          purchaser.secure_external_id(scope: Users::ReviewRemindersController::TOKEN_SCOPE)
        )
      else
        user_unsubscribe_review_reminders_url
      end
    end

    def price_with_tax_note(purchase, listed_cents, recurrence: nil)
      paid_cents = purchase.later_charge_cents_for(listed_cents)
      price =
        if recurrence
          formatted_price_in_currency_with_recurrence(paid_cents, purchase.displayed_price_currency_type, recurrence, purchase.subscription.charge_occurrence_count)
        else
          purchase.format_displayed_price_cents(paid_cents)
        end
      return price if !purchase.has_tax_label? || paid_cents < listed_cents

      "#{price} #{purchase.was_priced_tax_inclusive? ? "(including taxes)" : "(plus taxes)"}"
    end

    def deliver_subscription_email
      if @subject.nil?
        Rails.logger.warn("[CustomerLowPriorityMailer] Skipping subscription email delivery because @subject is nil; action=#{action_name}; subscription_id=#{@subscription&.id}")
        return
      end

      # The member can ask for the email that has a change to confirm again, and the link in the first one still has to work.
      query_params = { token: @manage_params ? @subscription.reusable_token : @subscription.refresh_token }
      query_params[:declined] = true if @declined
      query_params.merge!(@manage_params) if @manage_params
      @edit_card_url = manage_subscription_url(@subscription.external_id, query_params)
      options = {
        to: @subscription.email,
        subject: @subject,
        delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @subscription.original_purchase.seller, to: @subscription.email)
      }.merge(@delivery_options || {})

      mail options
    end
end
