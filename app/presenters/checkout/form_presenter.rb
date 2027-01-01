# frozen_string_literal: true

class Checkout::FormPresenter
  include CheckoutDashboardHelper

  attr_reader :pundit_user

  def initialize(pundit_user:)
    @pundit_user = pundit_user
  end

  def form_props
    seller = pundit_user.seller
    products = seller.products.visible.order(created_at: :desc).to_a
    cart_product = products.first
    {
      pages:,
      user: {
        display_offer_code_field: seller.display_offer_code_field?,
        recommendation_type: seller.recommendation_type,
        # nil hides the switch
        recommend_free_products: Feature.active?(:checkout_free_product_ranking, seller) ? seller.recommend_free_products : nil,
        tipping_enabled: seller.tipping_enabled?,
        # nil hides the switch
        tax_inclusive_pricing_enabled: Feature.active?(TaxInclusivePricing::FEATURE, seller) ? seller.tax_inclusive_pricing_enabled? : nil,
        ach_payments_enabled: seller.ach_payments_enabled?,
        gifting_disabled: seller.gifting_disabled?,
        link_disabled: seller.link_disabled?,
        paypal_card_funding_disabled: seller.paypal_card_funding_disabled?,
        # nil hides the section
        checkout_design: CheckoutDesign.released_to?(seller) ? CheckoutDesign.for_editing(seller).attributes.symbolize_keys : nil,
      },
      checkout_design_options:,
      cart_item: cart_product.present? ? CheckoutPresenter.new(logged_in_user: nil, ip: nil).checkout_product(cart_product, cart_product.cart_item({}), {}).merge({ quantity: 1, url_parameters: {}, referrer: "" }) : nil,
      custom_fields: seller.custom_fields.not_is_post_purchase.map(&:as_json),
      card_product: cart_product.present? ? ProductPresenter.card_for_web(product: cart_product) : nil,
      products: products.map { |product| { id: product.external_id, name: product.name, archived: product.archived? } },
      paypal_connect:,
      connect_account_fee_info:,
    }
  end

  private
    def checkout_design_options
      return unless CheckoutDesign.released_to?(pundit_user.seller)

      {
        fonts: SellerProfile::FONT_CHOICES,
        fonts_css_source: SellerProfile.seller_fonts_css_source,
        border_radii: SellerProfile::BORDER_RADIUS_CHOICES,
        spacings: CheckoutDesign::SPACING_CHOICES,
        store_theme: pundit_user.seller.seller_profile.slice(*CheckoutDesign::THEME_ATTRIBUTES).symbolize_keys,
      }
    end

    def paypal_connect
      seller = pundit_user.seller
      show_paypal_connect = Pundit.policy!(pundit_user, [:settings, :payments, seller]).paypal_connect? && seller.paypal_connect_enabled?
      paypal_merchant_account = seller.merchant_accounts.alive.paypal.first

      # The merchant email is optional display data fetched live from PayPal. Only
      # fetch it when the section will actually render, and never let a PayPal API
      # failure take down the whole Checkout settings page — worst case the email
      # is simply omitted from the connected-account card.
      if show_paypal_connect && paypal_merchant_account
        begin
          payment_integration_api = PaypalIntegrationRestApi.new(seller, authorization_header: PaypalPartnerRestCredentials.new.auth_token)
          merchant_account_response = payment_integration_api.get_merchant_account_by_merchant_id(paypal_merchant_account.charge_processor_merchant_id)
          paypal_merchant_account_email = merchant_account_response.parsed_response.try(:[], "primary_email")
          needs_dispute_permission = seller.paypal_connect_allowed? &&
            paypal_merchant_account.charge_processor_verified? &&
            Feature.active?(SubmitPaypalDisputeEvidenceJob::FEATURE_FLAG) &&
            dispute_update_permission_missing?(merchant_account_response.parsed_response)
        rescue => e
          Rails.logger.error("Checkout::FormPresenter PayPal merchant account fetch failed for seller #{seller.id}: #{e.class}: #{e.message}")
          ErrorNotifier.notify(e)
        end
      end

      {
        show_paypal_connect:,
        allow_paypal_connect: seller.paypal_connect_allowed?,
        unsupported_countries: PaypalMerchantAccountManager::COUNTRY_CODES_NOT_SUPPORTED_BY_PCP.map { |code| ISO3166::Country[code].common_name },
        email: paypal_merchant_account_email,
        charge_processor_merchant_id: paypal_merchant_account&.charge_processor_merchant_id,
        charge_processor_verified: paypal_merchant_account.present? && paypal_merchant_account.charge_processor_verified?,
        needs_email_confirmation: paypal_merchant_account.present? && paypal_merchant_account.meta.present? && paypal_merchant_account.meta["isEmailConfirmed"] == "false",
        paypal_disconnect_allowed: seller.paypal_disconnect_allowed?,
        paypal_disconnect_removes_payout_rail: seller.paypal_disconnect_removes_payout_rail?,
        paypal_disconnect_blocks_publishing: seller.paypal_disconnect_blocks_publishing?,
        # Which payout method the seller should be pointed at if disconnecting would leave them
        # with none. Sellers in countries we can pay out to a local bank account only get the bank
        # account option; everyone else sets a PayPal payout email. This mirrors what payout
        # settings will offer them once Connect is gone (User#can_setup_bank_payouts? /
        # #can_setup_paypal_payouts_without_paypal_connect?): the connected account itself makes
        # PayPal available while it is connected, and this copy is read before a disconnect.
        payout_setup_method: seller.can_setup_bank_payouts? && !seller.can_setup_paypal_payouts_without_paypal_connect? ? "bank_account" : "paypal_email",
        adult_content_paypal_block: seller.store_adult_paypal_block,
        needs_dispute_permission: needs_dispute_permission || false,
      }
    end

    # True only when PayPal returns Gumroad's grant and the grant lacks the permission. An answer
    # without a readable grant says nothing about it, so the seller is not asked to reconnect.
    def dispute_update_permission_missing?(details)
      scopes = PaypalDisputeCase.granted_scopes(details)
      scopes.any? && scopes.exclude?(PaypalDisputeCase::UPDATE_SCOPE)
    end

    def connect_account_fee_info
      seller = pundit_user.seller
      FeeInfoPresenter.new(seller:, country_code: seller.alive_user_compliance_info&.country_code).connect_account_fee_info
    end
end
