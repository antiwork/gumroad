# frozen_string_literal: true

# UK and EU buyers have a 14-day right to cancel an online purchase. For digital content it ends
# early only when the buyer expressly consented to immediate supply, acknowledged losing the right,
# and received confirmation of both (UK Consumer Contracts Regulations 2013 reg. 37, Directive
# 2011/83/EU art. 16(m)). Checkout asks for the two statements when the seller allows no refunds.
module Product::WithdrawalConsent
  extend ActiveSupport::Concern

  # The UK is in this list, and its regulations carry the same rule.
  WITHDRAWAL_CONSENT_COUNTRY_CODES = Compliance::Countries::EU_VAT_APPLICABLE_COUNTRY_CODES

  # A purchase stores the version it agreed to and its receipt repeats that version's text. Add a
  # version to change the wording; never edit or remove one that has been live.
  WITHDRAWAL_CONSENT_STATEMENTS = {
    "2026-12-23" => {
      immediate_supply: "I agree that delivery of this digital content starts immediately, before the 14-day cancellation period ends.",
      loss_of_right: "I understand that once delivery starts, I lose my 14-day legal right to cancel (right of withdrawal).",
    }.freeze,
  }.freeze
  CURRENT_WITHDRAWAL_CONSENT_VERSION = WITHDRAWAL_CONSENT_STATEMENTS.keys.last

  def requires_withdrawal_consent?
    Feature.active?(:no_refund_withdrawal_consent, user) && no_refunds_allowed? && supplies_only_digital_content?
  end

  def withdrawal_consent_props
    return unless requires_withdrawal_consent?

    {
      version: CURRENT_WITHDRAWAL_CONSENT_VERSION,
      country_codes: WITHDRAWAL_CONSENT_COUNTRY_CODES,
      statements: WITHDRAWAL_CONSENT_STATEMENTS.fetch(CURRENT_WITHDRAWAL_CONSENT_VERSION),
    }
  end

  private
    # Same precedence as Purchase::CreateService, which snapshots the policy onto the purchase.
    def no_refunds_allowed?
      policy = if user.account_level_refund_policy_enabled?
        user.refund_policy
      elsif product_refund_policy_enabled?
        product_refund_policy
      end
      policy&.max_refund_period_in_days == 0
    end

    # The two statements are only true for digital content. The right on a physical good cannot be
    # waived, and on a service or a membership it follows other rules. A pre-order is not supplied yet.
    def supplies_only_digital_content?
      return false if is_in_preorder_state? || printed_bundle_products.any?

      products = is_bundle? ? bundle_products.alive.includes(:product).map(&:product) : [self]
      products.none? do |product|
        product.is_in_preorder_state? || product.is_physical? || product.require_shipping? || product.is_recurring_billing? || Link::SERVICE_TYPES.include?(product.native_type)
      end
    end
end
