# frozen_string_literal: true

class CustomerPresenter
  LOST_DISPUTE_PILL_FEATURE = :lost_dispute_pill

  attr_reader :purchase

  def initialize(purchase:)
    @purchase = purchase
  end

  def missed_posts
    # A customer who unsubscribed (can_contact off) can't be emailed, so don't
    # offer the seller "Send missed posts" buttons that would only error out.
    return [] unless purchase.can_contact?

    posts = Installment.missed_for_purchase(purchase).order(published_at: :desc, id: :asc)
    posts.map do |post|
      {
        id: post.external_id,
        name: post.name,
        url: post.full_url,
        published_at: post.published_at,
      }
    end
  end

  def customer(pundit_user:, include_license_devices: false)
    offer_code = purchase.original_offer_code
    variant = purchase.variant_attributes.first
    review = purchase.alive_original_product_review
    product = purchase.link
    call = purchase.call
    commission = purchase.commission
    utm_link = purchase.utm_link
    {
      id: purchase.external_id,
      email: purchase.email,
      giftee_email: purchase.giftee_email,
      is_gift_sender_purchase: purchase.is_gift_sender_purchase,
      is_gift_receiver_purchase: purchase.is_gift_receiver_purchase,
      name: purchase.full_name.try(:strip).presence || purchase.purchaser&.name || "",
      physical: purchase.sku.present? ?
        {
          sku: purchase.sku.custom_name_or_external_id,
          order_number: purchase.external_id_numeric.to_s,
        } : nil,
      shipping: purchase.require_shipping? ?
        {
          address: purchase.shipping_information,
          price: purchase.formatted_shipping_amount,
          # A digital product can ask for an address too; only a parcel that the seller sends has tracking.
          tracking: purchase.ships_physical_good? && !purchase.shipped_by_lulu? ?
            purchase.shipment.present? ?
              {
                shipped: purchase.shipment.shipped?,
                url: purchase.shipment.calculated_tracking_url,
              } : { shipped: false } : nil,
          lulu_copies: purchase.latest_lulu_print_jobs.map { LuluPrintJobPresenter.new(_1).props },
        } : nil,
      is_bundle_purchase: purchase.is_bundle_purchase,
      is_existing_user: purchase.purchaser.present?,
      can_contact: purchase.can_contact?,
      product: {
        name: product.name,
        permalink: product.unique_permalink,
        native_type: product.native_type,
      },
      created_at: purchase.created_at.iso8601,
      price:
        {
          cents: listed_price_cents,
          cents_before_offer_code: listed_price_cents_before_offer_code,
          cents_refundable: purchase.amount_refundable_cents_in_currency,
          currency_type: purchase.displayed_price_currency_type.to_s,
          recurrence: (purchase.subscription || purchase.price)&.recurrence,
          is_single_charge: !!purchase.subscription&.single_charge?,
          tip_cents: listed_tip_cents,
        },
      quantity: purchase.quantity,
      discount: offer_code.present? ?
        offer_code.is_cents? ?
          { type: "fixed", cents: offer_code.amount_cents, code: offer_code.code } :
          { type: "percent", percents: offer_code.amount_percentage, code: offer_code.code }
        : nil,
      upsell: purchase.seller_upsell_purchase&.upsell&.name,
      subscription: purchase.subscription.present? ?
        {
          id: purchase.subscription.external_id,
          status: purchase.subscription.status,
          is_installment_plan: purchase.subscription.is_installment_plan,
          remaining_charges: purchase.subscription.has_fixed_length? ? purchase.subscription.remaining_charges_count : nil,
        } : nil,
      is_multiseat_license: purchase.is_multiseat_license,
      referrer: purchase.display_referrer,
      is_additional_contribution: purchase.is_additional_contribution,
      ppp: purchase.ppp_info,
      is_preorder: purchase.preorder.present? && purchase.is_preorder_authorization,
      affiliate: purchase.affiliate.present? ?
        {
          email: purchase.affiliate.affiliate_user.form_email,
          amount: Money.new(purchase.own_affiliate_credit_cents).format(no_cents_if_whole: true, symbol: true),
          type: purchase.affiliate.type,
        } : nil,
      license: purchase.linked_license.present? ?
        {
          id: purchase.linked_license.secure_external_id(scope: License::MANAGE_SECURE_ID_SCOPE, expires_at: License::MANAGE_TOKEN_TTL.from_now),
          key: purchase.linked_license.serial,
          enabled: !purchase.linked_license.disabled?,
          uses: purchase.linked_license.uses,
          devices: (LicenseDevicesPresenter.new(purchase.linked_license).props if include_license_devices && Pundit.policy!(pundit_user, [:audience, purchase]).manage_license?),
        } : nil,
      review: review.present? ?
        {
          rating: review.rating,
          message: review.message.presence,
          response: review.response ? {
            message: review.response.message,
          } : nil,
          videos: review_videos_props(alive_videos: review.alive_videos, pundit_user:),
        } : nil,
      call: call.present? ?
        {
          id: call.external_id,
          call_url: call.call_url,
          start_time: call.start_time.iso8601,
          end_time: call.end_time.iso8601,
        } : nil,
      commission: commission.present? ? {
        id: commission.external_id,
        files: commission.files.map { file_details(_1) },
        status: commission.status,
        files_are_editable: commission.files_are_editable?,
      } : nil,
      custom_fields: purchase_custom_fields_with_current_labels.map do |field|
        # `name` is the label snapshotted when the answer was saved; the field's current label keeps
        # the panel readable when the seller renames it or fixes a mislabelled one after the sale.
        attribute = field.custom_field&.name.presence || field.name
        if field[:type] == CustomField::TYPE_FILE
          { attribute:, type: "file", files: field.files.map { file_details(_1) } }
        else
          { attribute:, type: "text", value: field.value.to_s }
        end
      end,
      transaction_url_for_seller: purchase.transaction_url_for_seller,
      is_access_revoked: purchase.is_access_revoked? ?
          (Pundit.policy!(pundit_user, [:audience, purchase]).undo_revoke_access? || nil) :
          (Pundit.policy!(pundit_user, [:audience, purchase]).revoke_access? ? false : nil),
      paypal_refund_expired: purchase.paypal_refund_expired?,
      refunded: purchase.stripe_refunded?,
      partially_refunded: purchase.stripe_partially_refunded?,
      chargedback: chargedback?,
      dispute_lost: dispute_lost?,
      has_options: variant.present? || purchase.link.alive_variants.any?,
      option: variant.present? ?
        (variant.is_a?(Sku) ? variant.to_option_for_product : variant.to_option) :
        nil,
      can_edit_option: !purchase.version_printed_by_lulu?,
      utm_link: utm_link.present? ? {
        title: utm_link.title,
        utm_url: utm_link.utm_url,
        source: utm_link.utm_source,
        medium: utm_link.utm_medium,
        campaign: utm_link.utm_campaign,
        term: utm_link.utm_term,
        content: utm_link.utm_content,
      } : nil,
      download_count: download_count
    }
  end

  def download_count
    product = purchase.link
    # Without files of its own a bundle has nothing to download: each of its products has its own count.
    return nil if purchase.is_bundle_purchase? && !product.has_bundle_page?
    return nil if product.native_type == Link::NATIVE_TYPE_COFFEE

    purchase.url_redirect&.uses || 0
  end

  def charge
    {
      id: purchase.external_id,
      created_at: purchase.created_at.iso8601,
      partially_refunded: purchase.stripe_partially_refunded?,
      refunded: purchase.stripe_refunded?,
      amount_refundable: purchase.amount_refundable_cents_in_currency,
      currency_type: purchase.displayed_price_currency_type.to_s,
      transaction_url_for_seller: purchase.transaction_url_for_seller,
      is_upgrade_purchase: purchase.is_upgrade_purchase?,
      chargedback: chargedback?,
      dispute_lost: dispute_lost?,
      paypal_refund_expired: purchase.paypal_refund_expired?,
    }
  end

  # The part of `customer` that one row of the purchase history needs.
  def purchase_history_item
    {
      id: purchase.external_id,
      product: { name: purchase.link.name },
      created_at: purchase.created_at.iso8601,
      price: {
        cents: listed_price_cents,
        currency_type: purchase.displayed_price_currency_type.to_s,
        recurrence: (purchase.subscription || purchase.price)&.recurrence,
        is_single_charge: !!purchase.subscription&.single_charge?,
      },
      is_bundle_purchase: purchase.is_bundle_purchase,
      subscription: purchase.subscription.present? ?
        {
          status: purchase.subscription.status,
          is_installment_plan: purchase.subscription.is_installment_plan,
        } : nil,
      refunded: purchase.stripe_refunded?,
      partially_refunded: purchase.stripe_partially_refunded?,
      chargedback: chargedback?,
      dispute_lost: dispute_lost?,
    }
  end

  private
    def chargedback?
      purchase.chargedback? && !purchase.chargeback_reversed? && !purchase.stripe_refunded?
    end

    # Old chargebacks can have no dispute row. Those stay "Chargedback".
    def dispute_lost?
      return false unless chargedback? && Feature.active?(LOST_DISPUTE_PILL_FEATURE, purchase.seller)

      paid_purchase = purchase_paid_by_buyer
      return false if paid_purchase.nil?

      # The dispute is on the charge when the buyer paid for the cart with one charge.
      [*paid_purchase.disputes, paid_purchase.charge&.dispute].compact.max_by(&:id)&.lost? || false
    end

    # A chargeback also marks the products of a bundle and the receiver's copy of a gift,
    # but only the purchase that the buyer paid for has the dispute.
    def purchase_paid_by_buyer
      sale = purchase.is_bundle_product_purchase? ? purchase.bundle_purchase : purchase
      sale&.is_gift_receiver_purchase? ? sale.gift_received&.gifter_purchase : sale
    end

    # Completions are excluded from the sales-list query so they don't get their own
    # row; fold a charged completion into the deposit row so the list matches the
    # detail charges. `!failed?` is not enough: create_completion_purchase! links the
    # completion before it is successful, including in_progress rows that are still
    # waiting on SCA. Pending presentment settlement is already charged.
    def charged_commission_completion_purchase
      return unless purchase.is_commission_deposit_purchase?

      completion = purchase.commission&.completion_purchase
      return unless completion
      return unless completion.successful? || completion.pending_buyer_presentment_settlement?

      completion
    end

    def listed_price_cents
      (purchase.subscription&.current_subscription_price_cents || purchase.displayed_price_cents) +
        charged_commission_completion_purchase&.displayed_price_cents.to_i
    end

    def listed_price_cents_before_offer_code
      deposit = purchase.displayed_price_cents_before_offer_code(include_deleted: true) || purchase.displayed_price_cents
      completion = charged_commission_completion_purchase
      return deposit unless completion

      deposit + (completion.displayed_price_cents_before_offer_code(include_deleted: true) || completion.displayed_price_cents)
    end

    def listed_tip_cents
      deposit = purchase.tip&.value_cents
      completion = charged_commission_completion_purchase&.tip&.value_cents
      return deposit if completion.blank?

      deposit.to_i + completion
    end

    # Bundle product purchases reach this presenter without the sales list's includes.
    def purchase_custom_fields_with_current_labels
      purchase.purchase_custom_fields.tap do |fields|
        ActiveRecord::Associations::Preloader.new(records: fields.to_a, associations: :custom_field).call
      end
    end

    def file_details(file)
      {
        id: file.signed_id,
        name: File.basename(file.filename.to_s, ".*"),
        size: file.byte_size,
        extension: File.extname(file.filename.to_s).delete(".").upcase,
        key: file.key
      }
    end

    def review_videos_props(alive_videos:, pundit_user:)
      # alive_videos of different states are pre-loaded together to simplify
      # the query, and there is guaranteed to be at-most one pending and
      # at-most one approved video.
      pending = alive_videos.find(&:pending_review?)
      approved = alive_videos.find(&:approved?)

      [pending, approved]
        .compact
        .map { |video| ProductReviewVideoPresenter.new(video).props(pundit_user:) }
    end
end
