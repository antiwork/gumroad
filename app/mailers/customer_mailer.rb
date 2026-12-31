# frozen_string_literal: true

class CustomerMailer < ApplicationMailer
  include CurrencyHelper
  helper CurrencyHelper
  helper PreorderHelper
  helper ProductsHelper
  helper ApplicationHelper
  helper InstallmentsHelper

  layout "layouts/email", except: :send_to_kindle

  # A buyer's full history can run to hundreds of purchases (gumroad-private#1869: 752),
  # and rendering a receipt for each produced a multi-hundred-page email whose SMTP upload
  # timed out AFTER the relay accepted it — so every MailDeliveryJob retry delivered
  # another copy. Newest receipts are the ones a "resend my receipts" caller is after.
  GROUPED_RECEIPT_MAX_CHARGEABLES = 20

  # A caller's match can be its whole history (one buyer email matches 31,964 purchases), and
  # materialising an IN list that long dies at the session's 300s ceiling. Read it a window at a time.
  GROUPED_RECEIPT_LOOKBACK = 10 * GROUPED_RECEIPT_MAX_CHARGEABLES

  # A combined charge collapses its purchases into a single chargeable, so one window can resolve
  # to one receipt; read on until the template's fill is reachable, but stop after ten windows.
  GROUPED_RECEIPT_READ_WINDOWS = 10

  # One send per recipient + receipt set within this window. The claim is taken at render,
  # so a retry of a send that failed before SMTP handoff is also suppressed — acceptable,
  # because every caller of this mailer is a self-serve flow the buyer can re-trigger.
  GROUPED_RECEIPT_SEND_CLAIM_TTL = 24.hours

  # Window in which two carts of the same recipient cannot both send the same reminder. Longer than
  # any race (the loser reads the ledger seconds before the winner writes it), short enough that a
  # render dying before hand-off does not silence the reminder for the rest of the day.
  ABANDONED_CART_SEND_CLAIM_TTL = 1.hour

  def grouped_receipt(purchase_ids, recommendations: true)
    @recommendations = recommendations
    # Callers pass ids in any state; the email-reassignment flow includes failed purchases.
    @chargeables = read_renderable_chargeables(purchase_ids).first(GROUPED_RECEIPT_MAX_CHARGEABLES).reverse
    return if @chargeables.empty?

    # Re-check before the claim so a set that cannot be sent does not consume the 24h window.
    @chargeables = @chargeables.select(&:receipt_renderable?)
    return if @chargeables.empty?

    last_chargeable = @chargeables.last
    return unless claim_grouped_receipt_send(last_chargeable.orderable.email)

    # CUSTOMERS_MAIL_DOMAIN is send-only, so a missing Reply-To hard-bounces the buyer's reply.
    # One Reply-To serves the whole group, so a group spanning several support addresses goes to
    # support instead of to whichever seller happens to be newest.
    reply_targets = @chargeables.map(&:support_email).uniq
    @shared_reply_target = reply_targets.one?

    mail(
      to: last_chargeable.orderable.email,
      from: from_email_address_with_name(last_chargeable.seller.name, "noreply@#{CUSTOMERS_MAIL_DOMAIN}"),
      reply_to: @shared_reply_target ? reply_targets.first : SUPPORT_EMAIL,
      subject: "Receipts for Purchases",
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, to: last_chargeable.orderable.email)
    )
  end

  def receipt(purchase_id = nil, charge_id = nil, for_email: true, single_purchase: false)
    purchase = Purchase.find_by(id: purchase_id)
    @chargeable = if single_purchase || purchase&.split_charge_receipt_sent?
      purchase
    else
      Charge::Chargeable.find_by_purchase_or_charge!(
        purchase:,
        charge: Charge.find_by(id: charge_id)
      )
    end
    @email_name = __method__

    # MailSubject calls link_name on the first successful purchase and raises when that set is empty.
    return if @chargeable.successful_purchases.none?
    return if for_email && suppress_receipt_from_unproven_seller?(@chargeable)

    @receipt_presenter = ReceiptPresenter.new(@chargeable, for_email:)
    @order_receipt_url = receipt_purchase_url(@chargeable.external_id) if for_email && @chargeable.is_a?(Purchase) && @chargeable.whole_order_receipt_charge

    is_receipt_for_gift_receiver = receipt_for_gift_receiver?(@chargeable)
    @footer_template = "layouts/mailers/receipt_footer" unless is_receipt_for_gift_receiver
    graphics_light = !is_receipt_for_gift_receiver && Feature.active?(:graphics_light_receipt, @chargeable.seller)
    template = is_receipt_for_gift_receiver ? "gift_receiver_receipt" : (graphics_light ? "receipt_light" : "receipt")
    @email_brand, @button_style = @receipt_presenter.seller_branding&.values_at(:email_brand, :button_style) if template == "receipt"
    attach_invoice_pdf if for_email && !is_receipt_for_gift_receiver
    mail(
      to: @chargeable.orderable.email,
      from: from_email_address_with_name(@chargeable.seller.name, "noreply@#{CUSTOMERS_MAIL_DOMAIN}"),
      reply_to: @chargeable.support_email,
      subject: @receipt_presenter.mail_subject,
      template_name: template,
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @chargeable.seller, to: @chargeable.orderable.email)
    ) do |format|
      format.html { render(template, layout: graphics_light ? "layouts/email_light" : "layouts/email") }
    end
  end

  def preorder_receipt(preorder_id, link_id = nil, email = nil)
    @email_name = __method__
    if preorder_id.present?
      @preorder = Preorder.find_by(id: preorder_id)
      authorization_purchase = @preorder.authorization_purchase
      @product = @preorder.link
      email = authorization_purchase.email

      if authorization_purchase.ships_physical_good?
        purchase = authorization_purchase
        @shipping_info = {
          "full_name" => purchase.full_name,
          "street_address" => purchase.street_address,
          "city" => purchase.city,
          "zip_code" => purchase.zip_code,
          "state" => purchase.state,
          "country" => purchase.country
        }
      end
    else
      @product = Link.find(link_id)
    end
    mail(
      to: email,
      from: from_email_address_with_name(@product.user.name, "noreply@#{CUSTOMERS_MAIL_DOMAIN}"),
      reply_to: @product.support_email_or_default,
      subject: "You pre-ordered #{@product.name}!",
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @product.user, to: email)
    )
  end

  def refund(email, link_id, purchase_id)
    @product = Link.find(link_id)
    @purchase = purchase_id ? Purchase.find(purchase_id) : nil
    # For purchases charged in the buyer's own currency, lead with the purchase total in
    # that currency — the number that matches their card statement — with the canonical
    # USD total alongside. This reads the purchase's charge-time presentment row (written
    # and committed when the purchase was made) instead of the just-created Refund row:
    # this email is enqueued inside the refund transaction, so a fast worker (or a lagging
    # read replica) could otherwise look the refund up before it is visible and silently
    # fall back to the legacy USD-only rendering. Using the purchase total also keeps the
    # copy right when earlier partial/tax-only refunds preceded this final refund — the
    # email describes the original purchase, not the last refund's remainder.
    if @purchase&.buyer_presentment?
      @formatted_presentment_total = @purchase.formatted_buyer_presentment_total
      # The "(… USD)" figure shown alongside must actually be in USD.
      # formatted_total_transaction_amount is in the product's display currency, which is
      # not necessarily USD, so format the USD cents explicitly here instead.
      @formatted_usd_total = formatted_price("usd", @purchase.total_transaction_cents)
    end
    mail(
      to: email,
      from: from_email_address_with_name(@product.user.name, "noreply@#{CUSTOMERS_MAIL_DOMAIN}"),
      reply_to: @product.user.support_or_form_email,
      subject: "You have been refunded.",
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @product.user, to: email)
    )
  end

  # presentment_refund_amount_cents / presentment_refund_currency are the buyer-currency
  # amount of this specific refund, passed as plain values rather than a Refund id: the
  # job is enqueued inside the refund's database transaction, so a fast worker (or a
  # lagging read replica) could look the Refund row up before it is visible and silently
  # render the legacy USD-only email. Plain values survive that race. Both are nil for
  # non-presentment purchases and for jobs queued before these parameters existed.
  def partial_refund(email, link_id, purchase_id, refund_amount_cents_usd, refund_type, presentment_refund_amount_cents = nil, presentment_refund_currency = nil)
    @product = Link.find(link_id)
    @purchase = purchase_id ? Purchase.find(purchase_id) : nil
    amount_cents = usd_cents_to_currency(@product.price_currency_type, refund_amount_cents_usd, @purchase.rate_converted_to_usd)
    @formatted_refund_amount = formatted_price(@product.price_currency_type, amount_cents)
    if presentment_refund_currency.present? && presentment_refund_amount_cents.to_i > 0
      # Buyer-currency amount of this refund — the number that matches the buyer's card
      # statement — shown first, with the canonical USD amounts alongside.
      @formatted_presentment_refund_amount = StripeChargeProcessor.format_charge_presentment_amount(presentment_refund_amount_cents, presentment_refund_currency)
      # Amounts shown next to a "USD" label must actually be formatted in USD.
      # @formatted_refund_amount above is in the product's price currency and
      # formatted_total_transaction_amount is in the display currency — neither is
      # guaranteed to be USD, so format the USD cents explicitly for those labels.
      @formatted_usd_refund_amount = formatted_price("usd", refund_amount_cents_usd)
      @formatted_usd_total = formatted_price("usd", @purchase.total_transaction_cents) if @purchase
      # The purchase total in the currency the refund amount above is in. A PayPal capture
      # in a non-USD currency has no presentment row, only the charge-currency snapshot its
      # receipt is stated in; without this the total would be the canonical one, in a
      # different currency from the refund it sits next to.
      if @purchase&.buyer_presentment?
        @formatted_presentment_total = @purchase.formatted_buyer_presentment_total
      elsif @purchase&.document_currency == presentment_refund_currency.to_s.downcase
        @formatted_presentment_total = @purchase.format_document_amount(@purchase.document_presentment.presentment_total_cents)
      end
    end
    @refund_type = refund_type
    mail(
      to: email,
      from: from_email_address_with_name(@product.user.name, "noreply@#{CUSTOMERS_MAIL_DOMAIN}"),
      reply_to: @product.user.support_or_form_email,
      subject: "You have been #{@refund_type} refunded.",
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @product.user, to: email)
    )
  end

  # The default is a sentinel (not nil) so we can tell "queued before this
  # code shipped, with only two arguments" apart from "queued by the current
  # code with no UrlRedirect". Legacy jobs still in the queue at deploy time
  # deserialize with two arguments and must keep the old behavior (attach the
  # original file) — otherwise they'd hit the stamped-copy guard below and
  # the buyer would silently receive no email at all.
  LEGACY_SEND_TO_KINDLE_CALL = :__legacy_two_argument_call__

  def send_to_kindle(kindle_email, product_file_id, url_redirect_id = LEGACY_SEND_TO_KINDLE_CALL)
    product_file = ProductFile.find(product_file_id)
    legacy_call = url_redirect_id == LEGACY_SEND_TO_KINDLE_CALL
    url_redirect_id = nil if legacy_call

    # For stamp-enabled PDFs, attach the buyer-specific stamped copy instead
    # of the original upload — emailing the original would bypass the
    # seller's PDF stamping (watermarking) setting. The stamped copy lives on
    # the buyer's UrlRedirect, so we need that context to find it.
    s3_retrievable = product_file
    # Legacy two-argument jobs deliberately skip this branch: they carry no
    # purchase context, so there is no stamped copy to look up. Attaching the
    # original is exactly what the pre-deploy code would have sent for the
    # same job, so this adds no new exposure — it only exists for the
    # seconds-long window while pre-deploy jobs drain from the queue.
    if product_file.must_be_pdf_stamped? && !legacy_call
      url_redirect = url_redirect_id ? UrlRedirect.find_by(id: url_redirect_id) : nil
      stamped_pdf = url_redirect&.alive_stamped_pdfs&.find_by(product_file_id: product_file.id)
      if stamped_pdf.nil?
        # Never fall back to the original file for a stamp-enabled PDF — that
        # would email the un-watermarked upload and bypass the seller's
        # stamping setting. The controller only enqueues this mail once the
        # stamped copy exists, so this trips only if the stamped copy was
        # deleted in between. (Legacy two-argument jobs never reach this
        # guard — they're diverted above via LEGACY_SEND_TO_KINDLE_CALL.)
        # Dropping the mail is deliberate, but report it so the missed
        # delivery is visible instead of failing silently.
        ErrorNotifier.notify(
          "CustomerMailer#send_to_kindle: stamped PDF unavailable, not sending",
          product_file_id: product_file.id,
          url_redirect_id: url_redirect_id
        )
        return
      end

      s3_retrievable = stamped_pdf
    end

    temp_file = Tempfile.new
    s3_retrievable.s3_object.download_file(temp_file.path)
    temp_file.rewind
    attachments[product_file.filename_with_extension] = temp_file.read

    # tell amazon to convert the pdf to kindle-readable format
    mail(
      to: kindle_email,
      from: "noreply@#{CUSTOMERS_MAIL_DOMAIN}",
      subject: "convert",
      delivery_method_options: MailerInfo.default_delivery_method_options(domain: :customers)
    )
  end

  def paypal_purchase_failed(purchase_id)
    purchase = Purchase.find(purchase_id)
    @product = purchase.link
    mail(
      to: purchase.email,
      from: "noreply@#{CUSTOMERS_MAIL_DOMAIN}",
      subject: "Your purchase with PayPal failed.",
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @product.user, to: purchase.email)
    )
  end

  def subscription_restarted(subscription_id, reason = nil)
    @reason = reason
    @subscription = Subscription.find(subscription_id)
    @edit_card_url = manage_subscription_url(@subscription.external_id, token: @subscription.refresh_token)
    @purchase = @subscription.original_purchase
    @footer_template = "layouts/mailers/subscription_restarted_footer"
    seller = @subscription.link.user
    mail(
      to: @subscription.email,
      from: from_email_address_with_name(seller.name, "noreply@#{CUSTOMERS_MAIL_DOMAIN}"),
      reply_to: seller.support_or_form_email,
      subject: @subscription.is_installment_plan? ? "Your installment plan has been restarted." : "Your subscription has been restarted.",
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @purchase.seller, to: @subscription.email)
    )
  end

  def subscription_magic_link(subscription_id, email)
    @subscription = Subscription.find(subscription_id)

    return unless EmailFormatValidator.valid?(email)

    mail(
      to: email,
      subject: "Magic Link",
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :gumroad, to: email)
    )
  end

  def abandoned_cart_preview(recipient_id, installment_id)
    user = User.find(recipient_id)
    installment = Installment.find(installment_id)

    @installments = [{
      subject: installment.subject,
      message: installment.message_with_inline_abandoned_cart_products(products: installment.workflow.abandoned_cart_products)
    }]

    mail(to: user.email, subject: installment.subject) do |format|
      format.html { render :abandoned_cart }
    end
  end

  # `workflow_ids_with_product_ids` is a hash of { workflow_id.to_s => product_ids }
  def abandoned_cart(cart_id, workflow_ids_with_product_ids, is_preview = false)
    cart = Cart.find(cart_id)
    return if !cart.abandoned?
    recipient_email = cart.user&.email.presence || cart.email
    return if recipient_email.blank?

    # `.alive` is not redundant with `.published`: `Workflow#mark_deleted!` soft deletes the emails and
    # leaves `published_at` set, so a workflow deleted after this mail was queued still matches the
    # published scope with nothing to send (gumroad-private#5594).
    workflows = Workflow.where(id: workflow_ids_with_product_ids.keys).abandoned_cart_type.published.alive.includes(:alive_installments)

    # Re-checked at render time rather than trusted from scheduling: a run walks a month of
    # windows, so a buyer can complete the purchase between being selected and the mail being
    # delivered — that is exactly the shape the reported case had (gumroad-private#1626).
    # Skipped for previews, whose fixture cart is usually one the recipient has bought from.
    purchased_product_ids = is_preview ? [] : cart.purchased_product_ids

    @installments = workflows.filter_map do |workflow|
      # Anything but exactly one alive email drops this workflow and nothing else: `.sole` raises on
      # zero (deleted since the run selected it) and on two or more (a race between the email edits),
      # and the raise sat inside this `filter_map`, so it cost the cart every other seller's reminder
      # too (gumroad-private#5594).
      alive_installments = workflow.alive_installments.to_a
      next unless alive_installments.one?
      installment = alive_installments.first
      products = workflow.abandoned_cart_products.select do |product|
        product_id = ObfuscateIds.decrypt(product[:external_id])
        workflow_ids_with_product_ids[workflow.id.to_s].include?(product_id) &&
          purchased_product_ids.exclude?(product_id)
      end
      next if products.empty?

      {
        id: installment.id,
        subject: installment.subject,
        message: installment.message_with_inline_abandoned_cart_products(products:, checkout_url: checkout_url(host: UrlService.domain_with_protocol, cart_id: cart.secure_external_id(scope: "cart_login")))
      }
    end

    return if @installments.empty?

    unless is_preview
      # The unique index below only sees one cart, so a new guest cart for the same address restarts
      # the chain: the checkout link in the mail lands the visitor on a fresh cart, which is
      # abandoned the next day (gumroad-private#3941 — 12 sends in 21 days to a non-buyer).
      already_sent_installment_ids = previously_sent_installment_ids(cart, @installments.map { _1[:id] })
      @installments = @installments.reject { |installment| already_sent_installment_ids.include?(installment[:id]) }
      return if @installments.empty?

      # The ledger above is one insert per cart, so two carts of the same recipient can both read it
      # before either writes; the claim serialises them. It expires, so a failed render retries.
      @installments = @installments.select { |installment| claim_abandoned_cart_send(installment[:id], recipient_email) }
      return if @installments.empty?

      # Concurrent deliveries for the same cart can both pass the `cart.abandoned?` check
      # above, so the unique-indexed insert is the arbiter: an installment whose row lost
      # the race must not be mailed again (gumroad-private#1576).
      @installments = @installments.select do |installment|
        SentAbandonedCartEmail.create!(cart_id: cart.id, installment_id: installment[:id])
        true
      rescue ActiveRecord::RecordNotUnique
        false
      end
      return if @installments.empty?
    end

    subject = @installments.one? ? @installments.first[:subject] : "You left something in your cart"
    mail(
      to: recipient_email,
      subject:,
      from: "Gumroad <noreply@#{CUSTOMERS_MAIL_DOMAIN}>",
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, to: recipient_email)
    )
  end

  def review_response(review_response)
    # A worker's SELECTs read a replica (USE_DB_WORKER_REPLICAS), and the response row is seconds old
    # when this delayed render runs, so the review's `response` can come back empty and the template
    # dereferences nil. The presenter also reads the purchase and its purchaser, so both are preloaded
    # from the primary in the same block. TeamMailer#invite pins the same way.
    review = ApplicationRecord.connected_to(role: :writing) do
      ProductReview.includes(:response, purchase: :purchaser).find(review_response.product_review_id)
    end
    @review_presenter = ProductReviewPresenter.new(review).product_review_props
    @product = review.link
    seller = @product.user
    @seller_presenter = UserPresenter.new(user: seller).author_byline_props

    mail(
      to: review.purchase.email,
      subject: "#{@seller_presenter[:name]} responded to your review",
      from: from_email_address_with_name(seller.name, "noreply@#{CUSTOMERS_MAIL_DOMAIN}"),
      reply_to: seller.support_or_form_email,
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, to: review.purchase.email)
    )
  end

  def upcoming_call_reminder(call_id)
    call = Call.find(call_id)
    return unless call.eligible_for_reminder?

    @purchase = call.purchase
    @subject = "Your scheduled call with #{@purchase.seller.display_name} is tomorrow!"
    @item_info = ReceiptPresenter::ItemInfo.new(@purchase)
    mail(
      to: @purchase.email,
      subject: @subject,
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: :gumroad, to: @purchase.email)
    )
  end

  # Sent to a buyer who asked for a ZIP too large to wait on (see UrlRedirect#request_bundle_archive).
  def zip_ready(url_redirect_id)
    load_zip_email(url_redirect_id)
    mail_buyer_from_seller("Your ZIP of #{@product.name} is ready")
  end

  def zip_failed(url_redirect_id)
    load_zip_email(url_redirect_id)
    mail_buyer_from_seller("We couldn't prepare your ZIP of #{@product.name}")
  end

  def files_ready_for_download(purchase_id)
    # The sender locks the redirect row on the primary before it enqueues, so the row exists;
    # a replica can still miss one that is seconds old, and the render raises on the nil.
    @purchase = ApplicationRecord.connected_to(role: :writing) do
      Purchase.includes(:url_redirect).find(purchase_id)
    end
    @product = @purchase.link
    @url_redirect = @purchase.url_redirect

    mail_buyer_from_seller("Your files are ready for download!")
  end

  private
    def load_zip_email(url_redirect_id)
      @url_redirect = ApplicationRecord.connected_to(role: :writing) do
        UrlRedirect.includes(purchase: :link).find(url_redirect_id)
      end
      @purchase = @url_redirect.purchase
      @product = @purchase.link
    end

    # Sent in the seller's name, with replies going to the seller.
    def mail_buyer_from_seller(subject)
      mail(
        to: @purchase.email,
        from: from_email_address_with_name(@product.user.name, "noreply@#{CUSTOMERS_MAIL_DOMAIN}"),
        reply_to: @product.support_email_or_default,
        subject:,
        delivery_method_options: MailerInfo.random_delivery_method_options(domain: :customers, seller: @product.user, to: @purchase.email)
      )
    end

    # The invoice rides on the receipt. A PDF failure must never stop the receipt itself.
    def attach_invoice_pdf
      return unless AutoInvoiceEligibility.eligible?(@chargeable)

      pdf_bytes = InvoicePdfGenerator.new(@chargeable, billing_detail: @chargeable.purchaser&.billing_detail).call
      attachments["invoice-#{@chargeable.external_id_numeric_for_invoice}.pdf"] = pdf_bytes
    rescue StandardError => e
      ErrorNotifier.notify(e)
    end

    # Newest receipts are the ones a "resend my receipts" caller is after, so page newest-first;
    # the state filter stays in the window query so failed ids cannot eat the read budget.
    def read_renderable_chargeables(purchase_ids)
      scope = Purchase.where(id: purchase_ids).all_success_states_including_test
      chargeables = []

      GROUPED_RECEIPT_READ_WINDOWS.times do
        window = scope.order(id: :desc).limit(GROUPED_RECEIPT_LOOKBACK).includes(charge: [:order, :seller]).to_a
        break if window.empty?

        scope = scope.where("purchases.id < ?", window.last.id)
        # A blocked receipt must not take one of the twenty slots (gp#4366).
        renderable_chargeables(window.map { Charge::Chargeable.find_by_purchase_or_charge!(purchase: _1) }).uniq.each do |chargeable|
          next if chargeables.include?(chargeable) || suppress_receipt_from_unproven_seller?(chargeable)

          chargeables << chargeable
          break if chargeables.size >= GROUPED_RECEIPT_MAX_CHARGEABLES
        end
        break if chargeables.size >= GROUPED_RECEIPT_MAX_CHARGEABLES
      end

      chargeables
    end

    # Batched: a per-chargeable exists? is an N+1 on up to GROUPED_RECEIPT_MAX_CHARGEABLES entries.
    def renderable_chargeables(chargeables)
      purchases, charges = chargeables.partition { _1.is_a?(Purchase) }
      renderable_purchase_ids = Purchase.where(id: purchases.map(&:id))
        .all_success_states_including_test
        .pluck(:id).to_set
      renderable_charge_ids = ChargePurchase.where(charge_id: charges.map(&:id))
        .joins(:purchase)
        .where(purchases: { purchase_state: Purchase::ALL_SUCCESS_STATES_INCLUDING_TEST })
        .distinct
        .pluck(:charge_id).to_set

      chargeables.select do |chargeable|
        chargeable.is_a?(Purchase) ? renderable_purchase_ids.include?(chargeable.id) : renderable_charge_ids.include?(chargeable.id)
      end
    end

    # True when this render owns the send for this recipient + receipt set. NX so a
    # MailDeliveryJob retry that re-renders after a successful SMTP handoff (the
    # gumroad-private#1869 loop: the relay accepted the message but the final response
    # timed out) cannot deliver another copy. Fails open — losing a receipt to a Redis
    # blip is worse than a rare duplicate.
    def claim_grouped_receipt_send(email)
      digest = Digest::SHA256.hexdigest(@chargeables.map { _1.external_id }.sort.join(","))
      $redis.set(RedisKey.grouped_receipt_send_claim(email, digest), Time.current.to_i, nx: true, ex: GROUPED_RECEIPT_SEND_CLAIM_TTL.to_i)
    rescue => e
      ErrorNotifier.notify(e)
      true
    end

    def receipt_for_gift_receiver?(chargeable)
      chargeable.orderable.receipt_for_gift_receiver?
    rescue NotImplementedError
      false
    end

    # Installment ids this recipient has already been sent, over every cart they have ever had.
    # Counted by the address the mail would go to — the account's when the cart has one — so a cart
    # holding someone else's stale guest address does not suppress that person's reminder.
    #
    # Two lookups rather than one `COALESCE(users.email, carts.email) IN (?)`: an expression in the
    # filter denies the optimizer both index_carts_on_email and index_users_on_email, which turns a
    # per-cart lookup in the daily bulk job into a scan of every cart ever created (same reasoning as
    # Cart.owned_variant_ids_by_recipient).
    def previously_sent_installment_ids(cart, installment_ids)
      recipient_emails = Cart.recipient_emails_for(cart)
      return Set.new if recipient_emails.empty?

      sent = SentAbandonedCartEmail.where(installment_id: installment_ids)

      sent.joins(cart: :user)
        .where(users: { email: recipient_emails })
        .distinct
        .pluck(:installment_id)
        .concat(
          sent.joins(:cart)
            .where(carts: { user_id: nil, email: recipient_emails })
            .distinct
            .pluck(:installment_id)
        )
        .to_set
    end

    # True when this render owns the send for this recipient + installment. NX, so the losing side of
    # a race between two carts of the same recipient sends nothing; it expires, so a render that dies
    # before the mail is handed off leaves the reminder deliverable. Fails open — a Redis blip must
    # not silence a seller's reminder.
    def claim_abandoned_cart_send(installment_id, email)
      $redis.set(RedisKey.abandoned_cart_reminder_claim(installment_id, email), Time.current.to_i, nx: true, ex: ABANDONED_CART_SEND_CLAIM_TTL.to_i) ? true : false
    rescue => e
      ErrorNotifier.notify(e)
      true
    end

    # Free "purchases" from a brand-new seller make Gumroad mail anyone the receipt, with the
    # seller and product names in the From and subject (gp#4366). Paid orders always send: the
    # charge itself is the proof. Only the email is skipped; the buyer keeps access.
    def suppress_receipt_from_unproven_seller?(chargeable)
      # A purchase that carries its own price is already known to be paid, so it costs no second read.
      return false if chargeable.is_a?(Purchase) && chargeable.price_cents.to_i > 0

      purchases = chargeable.successful_purchases
      return false if purchases.any? { _1.price_cents.to_i > 0 }

      seller = chargeable.seller
      return false unless ContentModeration::GumroadImpersonation.unproven_seller?(seller)

      ContentModeration::GumroadImpersonation.gumroad_address?(chargeable.orderable.email) ||
        ContentModeration::GumroadImpersonation.impersonates?(seller.name) ||
        purchases.any? { ContentModeration::GumroadImpersonation.impersonates?(_1.link_name) }
    end
end
