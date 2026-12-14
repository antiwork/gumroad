# frozen_string_literal: true

##
# A collections of methods that determines user's status with certain features.
##

class User
  module FeatureStatus
    # Per-seller rollout: a business routes Connect by its legal entity's country, the same country
    # its Stripe account is opened in. Turning it on for a seller can move their card sales.
    LEGAL_ENTITY_COUNTRY_ROUTING_FEATURE = :stripe_connect_routing_by_legal_entity_country

    def merchant_migration_enabled?
      check_merchant_account_is_linked || (Feature.active?(:merchant_migration, self) &&
          StripeMerchantAccountManager::COUNTRIES_SUPPORTED_BY_STRIPE_CONNECT.include?(stripe_connect_routing_country_code))
    end

    def stripe_connect_routing_country_code
      compliance_info = alive_user_compliance_info
      return if compliance_info.nil?

      if Feature.active?(LEGAL_ENTITY_COUNTRY_ROUTING_FEATURE, self)
        compliance_info.legal_entity_country_code
      else
        compliance_info.country_code
      end
    end

    def paypal_connect_enabled?
      return false if alive_user_compliance_info.blank?

      country_code = ::Compliance::Countries.find_by_name(alive_user_compliance_info.country)&.alpha2
      return true if PaypalMerchantAccountManager::COUNTRY_CODES_NOT_SUPPORTED_BY_PCP.exclude?(country_code)

      PaypalMerchantAccountManager::COUNTRY_CODES_WITH_GRANDFATHERED_PCP.include?(country_code) && has_paypal_account_connected?
    end

    def paypal_connect_allowed?
      # The only eligibility requirement (beyond country support, which
      # `paypal_connect_enabled?` checks) is that the seller has set up how they
      # receive payouts — a bank account, PayPal payout email, or a connected
      # Stripe/PayPal account. Earlier gates (minimum sales, completed payouts,
      # compliant status) were removed in #6127; see issue #6118.
      has_payout_information?
    end

    def paypal_disconnect_allowed?
      !active_subscribers?(charge_processor_id: PaypalChargeProcessor.charge_processor_id) &&
        !active_preorders?(charge_processor_id: PaypalChargeProcessor.charge_processor_id)
    end

    # True when disconnecting the PayPal Connect account would leave the seller with no way to be
    # paid at all.
    #
    # A seller who has never saved a bank account or a PayPal payout email is still paid out:
    # User#paypal_payout_email falls back to the primary email on the connected PayPal account, and
    # PayoutSchedule#current_payout_processor then routes them to PayPal. That fallback disappears
    # the moment the account is disconnected, and because connecting PayPal requires payout
    # information to already exist (paypal_connect_allowed?), the seller cannot reconnect to undo
    # it. Support has had to restore the payout email by hand, so warn before the click instead.
    #
    # The cheap attribute check comes first so sellers who already have a payout email saved — the
    # common case — never pay for the merchant account lookups.
    def paypal_disconnect_removes_payout_rail?
      payment_address.blank? &&
        active_bank_account.blank? &&
        !has_stripe_account_connected? &&
        has_paypal_account_connected?
    end

    # True when that same disconnect would also stop the seller publishing products. Publishing
    # accepts a couple of things payouts do not (a Gumroad-managed Stripe account, or being a team
    # member), so it is a strictly narrower group than the one above and the warning should only
    # claim it when it holds. Mirrors can_publish_products? with the PayPal term removed.
    def paypal_disconnect_blocks_publishing?
      paypal_disconnect_removes_payout_rail? &&
        !is_team_member? &&
        stripe_account.blank? &&
        stripe_connect_account.blank?
    end

    def can_setup_bank_payouts?
      active_bank_account.present? || can_create_bank_payout_rail?
    end

    # False for India: Stripe refuses new IND accounts, so an existing rail is the only one the
    # seller will ever have.
    def can_create_bank_payout_rail?
      (native_payouts_supported? && !signed_up_from_india?) || signed_up_from_united_arab_emirates?
    end

    # A PayPal save deletes the bank rail; where it cannot be re-created the save is irreversible.
    def paypal_switch_loses_bank_rail?
      active_bank_account.present? && !active_bank_account.is_a?(CardBankAccount) && !can_create_bank_payout_rail?
    end

    # A connected PayPal account counts too: User#paypal_payout_email falls back to it, so such a
    # seller is already paid by PayPal with no address on file. Without this leg, a native-bank
    # country hides the PayPal form from them, so they can neither see nor change where their
    # payouts go, and saving their own address grandfathers them like any other PayPal payee.
    def can_setup_paypal_payouts?
      can_setup_paypal_payouts_without_paypal_connect? || has_paypal_account_connected?
    end

    # What can_setup_paypal_payouts? answers once PayPal Connect is disconnected. Anything that
    # tells a seller what to set up after a disconnect must ask this, since the Connect leg goes
    # away with it.
    def can_setup_paypal_payouts_without_paypal_connect?
      # `invalidated_paypal_payout_address` grandfathers the same way `payment_address` does: these
      # sellers qualified only because they had an address on file, and we are the ones who took it
      # off (Payment#invalidate_paypal_payout_address). Without this, invalidating revokes the PayPal
      # option in native-payout countries while the copy we send tells them to add a PayPal account.
      # The refused address itself is still refused, in UpdatePayoutMethod.
      payment_address.present? || invalidated_paypal_payout_address.present? || !native_payouts_supported? || signed_up_from_united_arab_emirates? || signed_up_from_egypt? || signed_up_from_kazakhstan? || signed_up_from_india?
    end

    # True when neither rail can reach the seller's compliance country: we do not offer bank payouts
    # there, and PayPal will not pay into an account registered there either.
    #
    # Messaging only — deliberately gates nothing. A seller here is still payable through a PayPal
    # account registered elsewhere, which is exactly what can_setup_paypal_payouts? keeps open for
    # them, so turning this into a block would strand the one cohort that has a way out.
    def no_payout_rail_in_compliance_country?
      return false if active_bank_account.present?

      country_code = alive_user_compliance_info&.legal_entity_country_code
      return false if country_code.blank?

      # US outlying areas have no PayPal country of their own; residents register under the US.
      country_code = "US" if ::Compliance::Countries::US_OUTLYING_AREA_ALPHA2.include?(country_code)

      !native_payouts_supported? &&
        PaypalPayoutProcessor::PAYOUT_RECEIVING_COUNTRY_CODES.exclude?(country_code)
    end

    def charge_paypal_payout_fee?
      Feature.active?(:paypal_payout_fee, self) &&
        !paypal_payout_fee_waived? &&
        PaypalPayoutProcessor::PAYPAL_PAYOUT_FEE_EXEMPT_COUNTRY_CODES.exclude?(alive_user_compliance_info&.legal_entity_country_code)
    end

    def stripe_disconnect_allowed?
      !has_stripe_account_connected? ||
          (!active_subscribers?(charge_processor_id: StripeChargeProcessor.charge_processor_id, merchant_account: stripe_connect_account) &&
              !active_preorders?(charge_processor_id: StripeChargeProcessor.charge_processor_id, merchant_account: stripe_connect_account))
    end

    def has_stripe_account_connected?
      merchant_migration_enabled? && stripe_connect_account.present?
    end

    # Per-seller rollout: a stored Connect link that does not route card sales stops blocking a
    # Gumroad-managed payout account, so the seller can add a bank account or debit card.
    MANAGED_ACCOUNT_BESIDE_INACTIVE_CONNECT_FEATURE = :managed_stripe_account_beside_inactive_connect

    def stripe_connect_blocks_managed_account?
      return false if stripe_connect_account.blank?

      has_stripe_account_connected? || Feature.inactive?(MANAGED_ACCOUNT_BESIDE_INACTIVE_CONNECT_FEATURE, self)
    end

    def has_paypal_account_connected?
      paypal_connect_account.present?
    end

    def can_publish_products?
      is_team_member? || stripe_account.present? || stripe_connect_account.present? || paypal_connect_account.present? || payment_address.present?
    end

    def pay_with_paypal_enabled?
      # PayPal sales have been disabled for this creator by admin (mostly due to high chargeback rate)
      return false if disable_paypal_sales?

      # PayPal Connect is not enabled, fallback to old PayPal mode
      return Feature.inactive?(:disable_braintree_sales, self) unless paypal_connect_enabled?

      # If PayPal Connect is supported, check if user has connected a Merchant Account
      merchant_accounts.alive.charge_processor_alive.paypal.exists?
    end

    # Profile fields that count when deciding whether to hide PayPal on the seller's products.
    # The bio is left out: it is free text about the seller, and one word in it would hide PayPal
    # on every product of the store.
    PAYPAL_ADULT_KEYWORD_PROFILE_FIELDS = %i[name username].freeze

    # The first of the given profile fields that holds an adult keyword, with the keyword, or nil.
    # With the default fields, one match rates every product of the seller as adult
    # (Link#has_adult_keywords?).
    def adult_keyword_profile_match(fields = %i[name username bio])
      fields.each do |field|
        keyword = AdultKeywordDetector.matched_keyword(public_send(field))
        return { field:, keyword: } if keyword
      end
      nil
    end

    # Why checkout hides PayPal on every product of this seller because the store is rated as
    # adult content, or nil. CheckoutPresenter#supports_paypal hides PayPal on a product where
    # Link#hides_paypal_as_adult? is true while disable_nsfw_paypal_connect_sales is active, and
    # these seller-level reasons make it true for every product.
    def store_adult_paypal_block
      return unless Feature.active?(:disable_nsfw_paypal_connect_sales)
      return if Feature.active?(:disable_paypal_sales)
      return { field: :all_adult_products, keyword: nil } if all_adult_products?

      adult_keyword_profile_match(PAYPAL_ADULT_KEYWORD_PROFILE_FIELDS)
    end

    def pay_with_card_enabled?
      return true unless check_merchant_account_is_linked?

      merchant_accounts.alive.charge_processor_alive.stripe.exists?
    end

    def native_paypal_payment_enabled?
      merchant_account(PaypalChargeProcessor.charge_processor_id).present?
    end

    def has_payout_information?
      active_bank_account.present? || payment_address.present? || has_stripe_account_connected? || has_paypal_account_connected?
    end

    def can_disable_vat?
      false
    end

    def waive_gumroad_fee_on_new_sales?
      timezone_for_gumroad_day = gumroad_day_timezone.presence || timezone
      is_today_gumroad_day = Time.now.in_time_zone(timezone_for_gumroad_day).to_date == $redis.get(RedisKey.gumroad_day_date)&.to_date
      is_today_gumroad_day || Feature.active?(:waive_gumroad_fee_on_new_sales, self)
    end
  end
end
