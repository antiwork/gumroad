# frozen_string_literal: true

class LibraryTransferPresenter
  include CurrencyHelper

  MAX_LISTED_PRODUCTS = 20

  def initialize(transfer:, recipient:)
    @transfer = transfer
    @recipient = recipient
  end

  # "ready" is the only status that shows anything about the transfer or lets it be accepted.
  def status
    return "unavailable" if @transfer.nil? || !@transfer.sender&.account_active? || !LibraryTransfer.enabled_for?(@transfer.sender)
    return "own" if @transfer.sender_id == @recipient.id
    return "wrong_account" unless @transfer.addressed_to?(@recipient)
    return "unconfirmed" unless @recipient.confirmed?
    return "unavailable" if @transfer.purchases.none?

    "ready"
  end

  def props
    return { status:, transfer: nil } unless status == "ready"

    {
      status:,
      transfer: {
        token: @transfer.token,
        sender_email: @transfer.sender.email,
        everything: @transfer.everything?,
        product_names:,
        product_count: @transfer.everything? ? listed_purchases.count : 1,
        memberships:,
        has_saved_card: @recipient.credit_card.present?,
      },
    }
  end

  private
    # One product can bring others along (a bundle moves whole), so ask the service what really moves.
    def single_group
      @_single_group ||= Purchase::TransferOwnershipService.new(from: @transfer.sender).group_for(@transfer.purchases.first)
    end

    def product_names
      return [single_group.name] unless @transfer.everything?

      listed_purchases.includes(:link).order(id: :desc).limit(MAX_LISTED_PRODUCTS).map { _1.link.name }
    end

    # A bundle is listed once, without its own products.
    def listed_purchases
      purchases = @transfer.purchases
      bundled = BundleProductPurchase.where(bundle_purchase_id: purchases.select(:id)).select(:product_purchase_id)
      purchases.where.not(id: bundled)
    end

    # What the recipient starts paying for by accepting.
    def memberships
      subscriptions = if @transfer.everything?
        Subscription.where(id: @transfer.purchases.where.not(subscription_id: nil).select(:subscription_id))
          .includes(:link, :original_purchase, :last_payment_option)
      else
        single_group.subscriptions
      end
      subscriptions = subscriptions.select { _1.alive?(include_pending_cancellation: false) && !_1.charges_completed? && !_1.is_installment_plan? }
      subscriptions.filter_map do |subscription|
        price_cents = subscription.current_subscription_price_cents
        next unless price_cents.positive?

        {
          name: subscription.link.name,
          price: formatted_price_in_currency_with_recurrence(
            subscription.original_purchase.later_charge_cents_for(price_cents),
            subscription.link.price_currency_type,
            subscription.recurrence,
            subscription.charge_occurrence_count
          ),
          renews_on: subscription.end_time_of_subscription.to_date.to_fs(:long),
        }
      end
    end
end
