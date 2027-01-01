# frozen_string_literal: true

class ReceiptPresenter::ItemInfo
  include ActionView::Helpers::TextHelper
  include ActionView::Helpers::UrlHelper
  include CurrencyHelper
  include PreorderHelper
  include ProductsHelper
  include BasePrice::Recurrence
  include BuyerPresentmentDisplay

  attr_reader :product, :purchase

  # presentment_currency is the currency the receipt as a whole is stated in, decided once
  # by ReceiptPresenter (see BuyerPresentmentDisplay) and handed down. An item line cannot
  # make that call on its own: a charge where only some purchases can be stated in the
  # buyer's currency prints entirely in canonical USD, and a line that independently chose
  # the buyer's currency would sit under a USD total. Left undecided by the mails that
  # render a single item section with no receipt around it (the upcoming-call reminder),
  # which then decide from this purchase alone.
  def initialize(purchase, presentment_currency: BuyerPresentmentDisplay::PRESENTMENT_CURRENCY_UNDECIDED, screen_seller_text: true, included_purchases: [])
    @screen_seller_text = screen_seller_text
    @product = purchase.link
    @purchase = purchase
    @seller = purchase.link.user
    @subscription = purchase.subscription
    @presentment_currency = presentment_currency
    @included_items = included_purchases.map { self.class.new(_1, presentment_currency:, screen_seller_text:) }
  end

  def props
    {
      notes:,
      custom_receipt_note:,
      show_download_button:,
      license_key:,
      gift_attributes:,
      general_attributes:,
      included_attributes:,
      product: product_props,
      manage_subscription_note:
    }
  end

  # Also read by the seller's sale notification to decide whether to link the buyer's receipt.
  def show_download_button
    !purchase.is_gift_sender_purchase &&
    !purchase.is_preorder_authorization &&
    (purchase.url_redirect.present? || purchase.is_commission_completion_purchase?) &&
    purchase.link.native_type != Link::NATIVE_TYPE_COFFEE &&
    !empty_member_bundle_without_content?
  end

  protected
    # What a bundled product adds to a receipt that shows the bundle as one item. Its name is a
    # label with no value, which the attributes table renders as a heading.
    def attributes_within_bundle
      [
        { label: product.name },
        *[
          *call_attributes,
          variant_attribute,
          quantity_or_seats_attribute,
          *custom_fields_attributes,
          ({ label: "License key", value: license_key } if license_key)
        ].compact.reject { _1[:value].blank? }
      ]
    end

    def fulfillment_notes
      [physical_product_note, rental_product_note].compact
    end

  private
    attr_reader :seller, :subscription, :included_items

    # True when this line should be stated in the buyer's currency: the document as a
    # whole settled on one buyer currency, AND this particular purchase has the
    # buyer-currency amounts to print. The second condition matters for bundles — an item
    # line can be a bundle product purchase, which has no presentment row of its own even
    # though the bundle purchase the buyer was actually charged for does.
    def show_buyer_presentment_amounts?
      return @_show_buyer_presentment_amounts if defined?(@_show_buyer_presentment_amounts)

      @_show_buyer_presentment_amounts =
        presentment_currency_or_decide([purchase]).present? && purchase.document_presentment.present?
    end

    def product_props
      @_product_props ||= ProductPresenter.card_for_email(product:)
    end

    def notes
      [
        free_trial_purchase_note,
        *fulfillment_notes,
        preorder_note,
        *included_items.flat_map { _1.fulfillment_notes },
        withdrawal_consent_note
      ].compact.uniq
    end

    # The confirmation of both statements on a durable medium, without which the right is not lost.
    def withdrawal_consent_note
      consented_purchase = purchase.is_bundle_product_purchase? ? purchase.bundle_purchase : purchase
      statements = Product::WithdrawalConsent::WITHDRAWAL_CONSENT_STATEMENTS[consented_purchase&.withdrawal_consent_version]
      return if statements.blank?

      date = Time.zone.parse(consented_purchase.withdrawal_consent_at).to_fs(:formatted_date_abbrev_month)
      "You confirmed these two statements at checkout on #{date}: “#{statements[:immediate_supply]}” “#{statements[:loss_of_right]}”"
    end

    def custom_receipt_note
      text = product.custom_receipt_text.presence
      return text unless @screen_seller_text

      ContentModeration::SellerMailTextGuard.screen(text, seller:, source: "receipt custom text on product ##{product.id}")
    end

    def free_trial_purchase_note
      return unless purchase.is_free_trial_purchase?

      "Your free trial has begun!"
    end

    def physical_product_note
      return unless purchase.ships_physical_good? || printed_copy_in_bundle?
      return if purchase.is_gift_sender_purchase
      # Each of its products has its own note.
      return if purchase.is_bundle_purchase? && lulu_copies.any?

      if purchase.is_preorder_authorization
        "The shipment will occur soon after #{displayable_release_at_date_and_time(
            purchase.link.preorder_link.release_at,
            purchase.link.user.timezone
          )}."
      elsif (lulu_copy = lulu_copies.find { _1["base_variant_id"].in?(purchase.variant_attributes.map(&:id)) })
        lulu_note(lulu_copy["quantity"])
      else
        "Your order will ship shortly. The creator will notify you when your package is on its way."
      end
    end

    def lulu_note(quantity)
      copies = "We're having your #{quantity == 1 ? "copy" : "#{quantity} copies"} of #{product.name} printed"
      # The mail about the parcel goes to the giver.
      return "#{copies} and sent to you." if purchase.is_gift_receiver_purchase?

      "#{copies}. We'll email you when #{quantity == 1 ? "it ships" : "they ship"}."
    end

    # Lulu's copies are on the purchase that paid for them: the bundle's for its products, and the giver's for a gift.
    def lulu_copies
      @_lulu_copies ||= begin
        paid_purchase = purchase.is_bundle_product_purchase? ? purchase.bundle_purchase : purchase
        paid_purchase = paid_purchase.gift_received&.gifter_purchase if paid_purchase&.is_gift_receiver_purchase?
        paid_purchase&.lulu_copies.to_a
      end
    end

    # The bundle's own purchase is the one that ships, but the receipt lists its products instead.
    def printed_copy_in_bundle?
      return false unless purchase.is_bundle_product_purchase?

      printed_ids = purchase.bundle_purchase&.printed_bundle_variant_ids
      printed_ids.present? && purchase.variant_attributes.any? { printed_ids.include?(_1.id) }
    end

    def rental_product_note
      return unless purchase.is_rental

      "Your rental of #{purchase.link.name} will expire in 30 days or 72 hours after you begin viewing it."
    end

    def preorder_note
      return unless purchase.is_preorder_authorization

      "You'll get it on #{displayable_release_at_date_and_time(
          purchase.link.preorder_link.release_at,
          purchase.link.user.timezone
        )}."
    end

    # Empty-member bundles still render on the receipt (see Chargeable#unbundled_purchases).
    # Hide View content when there are no live members and the parent has no files/rich
    # content of its own. Do not call Purchase.product_installments here: that path is too
    # expensive for receipt render. Posts-only download pages stay reachable from the
    # library row for signed-in buyers.
    def empty_member_bundle_without_content?
      return false unless purchase.is_bundle_purchase?
      return false if purchase.product_purchases.exists?

      redirect = purchase.url_redirect
      return true if redirect.blank?

      redirect.alive_product_files.none? && redirect.rich_content_json.blank?
    end

    def license_key
      return if purchase.license_key.blank?
      return if purchase.is_gift_sender_purchase

      purchase.license_key
    end

    def gift_attributes
      return [] unless purchase.is_gift_sender_purchase

      [gift_sender_attribute, gift_message_attribute].compact
    end

    def gift_sender_attribute
      {
        label: "Gift sent to",
        value: purchase.giftee_name_or_email
      }
    end

    def gift_message_attribute
      value = purchase.gift_note.strip
      return if value.blank?

      {
        label: "Message",
        value:
      }
    end

    def general_attributes
      [
        call_attributes,
        bundle_attribute,
        variant_attribute,
        product_unit_price_attribute,
        tip_attribute,
        quantity_or_seats_attribute,
        custom_fields_attributes,
        refund_policy_attribute
      ].flatten.compact
    end

    def included_attributes
      included_items.flat_map { _1.attributes_within_bundle }
    end

    def bundle_attribute
      return unless purchase.is_bundle_product_purchase

      bundle_product = purchase.bundle_purchase.link
      {
        label: "Bundle",
        value: link_to(bundle_product.name, bundle_product.long_url, target: "_blank").html_safe
      }
    end

    def variant_attribute
      return unless purchase.variant_names&.any?
      return if purchase.link.native_type === Link::NATIVE_TYPE_COFFEE

      {
        label: purchase.link.native_type === Link::NATIVE_TYPE_CALL ? "Duration" : "Variant",
        value: variant_names_displayable(purchase.variant_names),
      }
    end

    def product_unit_price_attribute
      return if purchase.free_purchase?

      {
        label: purchase.link.native_type === Link::NATIVE_TYPE_COFFEE ? "Donation" : "Product price",
        value: show_buyer_presentment_amounts? ? purchase.formatted_document_price_per_unit : purchase.formatted_total_display_price_per_unit
      }
    end

    def tip_attribute
      return unless purchase.tip.present?

      {
        label: "Tip",
        value: show_buyer_presentment_amounts? ? purchase.formatted_document_tip : format_just_price_in_cents(purchase.total_tip_cents, purchase.displayed_price_currency_type),
      }
    end

    def quantity_or_seats_attribute
      @_quantity_or_seats_attribute ||= begin
        return if purchase.quantity <= 1
        return if purchase.is_gift_sender_purchase
        return if purchase.link.native_type === Link::NATIVE_TYPE_COFFEE

        label = if purchase.license_key.present? && purchase.is_multiseat_license?
          "Number of seats"
        else
          "Quantity"
        end
        {
          label:,
          value: purchase.quantity,
        }
      end
    end

    def custom_fields_attributes
      purchase.custom_fields.map { custom_field_attributes(_1) }
    end

    def custom_field_attributes(field)
      case field[:type]
      when CustomField::TYPE_TERMS then
        {
          label: "Terms and Conditions",
          value: link_to(field[:name], field[:name], target: "_blank").html_safe,
        }
      when CustomField::TYPE_CHECKBOX
        {
          label: field[:name],
          value: field[:value] ? "Yes" : "No",
        }
      else
        {
          label: field[:name],
          value: field[:value],
        }
      end
    end

    def refund_policy_attribute
      # Bundle product purchases' refund policy is on the bundle purchase, not the individual product purchases.
      with_refund_policy = purchase.is_bundle_product_purchase ? purchase.bundle_purchase : purchase
      # Gift purchases' refund policy is on the gift sender's purchase, not the giftee's purchase.
      with_refund_policy = with_refund_policy.is_gift_receiver_purchase ? with_refund_policy.gift.gifter_purchase : with_refund_policy
      refund_policy = with_refund_policy.purchase_refund_policy

      return unless refund_policy.present?

      {
        label: refund_policy.title,
        value: refund_policy.fine_print,
      }
    end

    def call_schedule_attribute
      return unless purchase.call.present?

      {
        label: "Call schedule",
        value: [purchase.call.formatted_time_range, purchase.call.formatted_date_range],
      }
    end

    def call_url_attribute
      return unless purchase.call&.call_url.present?

      {
        label: "Call link",
        value: purchase.call.call_url,
      }
    end

    def call_attributes
      [call_schedule_attribute, call_url_attribute].compact
    end

    def manage_subscription_note
      return if subscription.blank?

      @_manage_subscription_note ||=
        if subscription.is_installment_plan?
          manage_installment_plan_note
        else
          manage_membership_note
        end
    end

    def manage_membership_note
      return if purchase.is_gift_receiver_purchase && subscription.credit_card_id.blank?
      return gift_subscription_renewal_note if subscription.gift? && subscription.credit_card_id.blank?
      return single_charge_membership_note if subscription.single_charge? && !purchase.is_free_trial_purchase?
      return free_membership_note if purchase.free_membership_purchase?

      <<~HTML.squish.html_safe
        You will be charged once #{recurrence_long_indicator(subscription.recurrence)}.
        If you would like to manage your membership you can visit
        #{link_to("subscription settings", manage_subscription_href, target: "_blank")}.
      HTML
    end

    def free_membership_note
      <<~HTML.squish.html_safe
        Your free membership renews once #{recurrence_long_indicator(subscription.recurrence)}.
        If you would like to manage your membership you can visit
        #{link_to("subscription settings", manage_subscription_href, target: "_blank")}.
      HTML
    end

    # A fixed-length membership whose duration is a single billing period only
    # charges once, so telling the buyer they "will be charged once a year"
    # reads like an auto-renewing subscription. Free-trial receipts keep the
    # regular wording above because their one charge hasn't happened yet.
    def single_charge_membership_note
      <<~HTML.squish.html_safe
        You will not be charged again for this membership.
        Your membership ends on #{subscription.end_time_of_subscription.to_fs(:formatted_date_abbrev_month)}.
        If you would like to manage your membership you can visit
        #{link_to("subscription settings", manage_subscription_href, target: "_blank")}.
      HTML
    end

    def manage_installment_plan_note
      # Dates stay in UTC like the order date and upcoming-payment lines on the same receipt.
      final_charge_at = subscription.expected_final_charge_time
      final_charge_sentence =
        if final_charge_at.present?
          "Your final charge will be on #{final_charge_at.to_fs(:formatted_date_abbrev_month)}."
        end

      <<~HTML.squish.html_safe
        Installment plan initiated on #{subscription.created_at.to_fs(:formatted_date_abbrev_month)}.
        #{final_charge_sentence}
        You can manage your payment settings #{link_to("here", manage_subscription_href, target: "_blank")}.
      HTML
    end

    def manage_subscription_href
      Rails.application.routes.url_helpers.manage_subscription_url(
        subscription.external_id,
        { host: UrlService.domain_with_protocol },
      )
    end

    def gift_subscription_renewal_note
      "Note that #{purchase.giftee_name_or_email}’s membership will not automatically renew."
    end
end
