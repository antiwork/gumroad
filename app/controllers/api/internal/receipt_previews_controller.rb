# frozen_string_literal: true

class Api::Internal::ReceiptPreviewsController < Api::Internal::BaseController
  include FetchProductByUniquePermalink
  include CurrencyHelper

  before_action :authenticate_user!
  before_action :fetch_product_by_unique_permalink

  def show
    e404 if @product.nil? || @product.user != current_seller

    @product.custom_receipt_text = scalar_param(:custom_receipt_text)
    @product.custom_view_content_button_text = scalar_param(:custom_view_content_button_text)
    if Feature.active?(:bundle_combined_receipt, current_seller) && params.key?(:combined_receipt_enabled)
      @product.combined_receipt_enabled = scalar_param(:combined_receipt_enabled) == "true"
    end
    purchase_preview = build_purchase_preview

    unless purchase_preview.valid?
      error_message = purchase_preview.errors.full_messages.join(", ")
      return render json: { error: error_message }, status: :unprocessable_entity
    end

    # The synthetic preview purchase has no real product id for the recommendation
    # lookup to key off — disable recommendations rather than let it crash.
    receipt_presenter = ReceiptPresenter.new(purchase_preview, for_email: false, recommendations: false, screen_seller_text: false)

    rendered_html = ApplicationController.renderer.render(
      template: "customer_mailer/receipt",
      layout: "email",
      assigns: {
        chargeable: purchase_preview,
        receipt_presenter:,
        **receipt_presenter.seller_branding.to_h
      }
    )

    premailer = Premailer::Rails::CustomizedPremailer.new(rendered_html)

    # The subject rides along with the body so the preview chrome shows the SAME state the
    # rendered receipt reflects (including unsaved edits applied above). Computing the subject
    # client-side from form state instead would let the two disagree — the body comes from
    # this response while the subject would come from unsaved client state.
    render json: {
      subject: receipt_presenter.mail_subject,
      html: premailer.to_inline_css
    }
  end

  private
    # The preview takes unsaved form values straight off the query string, where only the
    # string the form sends is meaningful. `?custom_receipt_text[]=x` would otherwise reach
    # the receipt template as an Array and raise in simple_format.
    def scalar_param(key)
      value = params[key]
      value.is_a?(String) ? value : nil
    end

    def build_purchase_preview
      price_cents = @product.price_cents || 0

      purchase_preview = PurchasePreview.new(
        link: @product,
        seller: @product.user,
        created_at: Time.current,
        quantity: 1,
        custom_fields: [],
        formatted_total_display_price_per_unit: MoneyFormatter.format(price_cents, @product.price_currency_type.to_sym, no_cents_if_whole: true, symbol: true),
        shipping_cents: 0,
        displayed_price_currency_type: @product.price_currency_type,
        url_redirect: OpenStruct.new(
          token: "preview_token"
        ),
        displayed_price_cents: price_cents,
        support_email: @product.user.support_or_form_email,
        charged_amount_cents: get_usd_cents(@product.price_currency_type, price_cents),
        external_id_for_invoice: "preview_order_id"
      )

      purchase_preview.product_purchases = build_product_purchase_previews(purchase_preview)
      purchase_preview.unbundled_purchases =
        if purchase_preview.product_purchases.present? && !@product.has_bundle_page?
          purchase_preview.product_purchases
        else
          [purchase_preview, *purchase_preview.product_purchases]
        end
      purchase_preview.successful_purchases = [purchase_preview]
      purchase_preview.orderable = purchase_preview
      purchase_preview.purchase_refund_policy = build_purchase_refund_policy

      purchase_preview
    end

    # A bundle's receipt is made of the free purchases of its products.
    def build_product_purchase_previews(bundle_purchase)
      return [] unless @product.is_bundle?

      @product.bundle_products.alive.in_order.includes(:product, :variant).map do |bundle_product|
        PurchasePreview.new(
          link: bundle_product.product,
          seller: @product.user,
          created_at: bundle_purchase.created_at,
          quantity: bundle_product.quantity,
          custom_fields: [],
          shipping_cents: 0,
          displayed_price_cents: 0,
          url_redirect: bundle_purchase.url_redirect,
          variant_names: [bundle_product.variant&.name].compact,
          is_bundle_product_purchase: true,
          bundle_purchase:
        )
      end
    end

    # Mirrors Purchase::CreateService so the preview shows the policy the buyer's receipt will.
    def build_purchase_refund_policy
      seller = @product.user
      policy = if seller.account_level_refund_policy_enabled?
        seller.refund_policy
      elsif @product.product_refund_policy_enabled?
        @product.product_refund_policy
      end
      return if policy.blank?

      PurchaseRefundPolicy.new(
        max_refund_period_in_days: policy.max_refund_period_in_days,
        title: policy.title,
        fine_print: policy.fine_print
      )
    end
end
