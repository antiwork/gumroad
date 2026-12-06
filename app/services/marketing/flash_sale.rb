# frozen_string_literal: true

# One-click flash sale: a prefilled 48-hour sale (auto-applied code, window, scheduled email blast)
# that the seller reviews and sends. Writes an OfferCode and a scheduled Installment; nothing is
# written until `launch!`. Off unless the :flash_sale flag is on for the seller and the seller is
# not in the marketing holdout (see Feature.active?).
module Marketing::FlashSale
  FLAG = :flash_sale
  DURATION = 48.hours
  MIN_LEAD_TIME = 5.minutes
  MAX_LEAD_TIME = 14.days
  MAX_PERCENT_OFF = 30
  MAX_PURCHASE_COUNT_CAP = 1_000
  TIERS = {
    "light" => { percent_off: 10, max_purchase_count: 100 },
    "standard" => { percent_off: 20, max_purchase_count: 100 },
    "big" => { percent_off: 30, max_purchase_count: 50 },
  }.freeze

  class Error < StandardError; end

  Plan = Struct.new(:tier, :percent_off, :code, :valid_at, :expires_at, :max_purchase_count, :email_subject, :email_body, keyword_init: true)

  def self.enabled_for?(seller)
    Feature.active?(FLAG, seller)
  end

  def self.default_start(now = Time.current)
    now.beginning_of_hour + 2.hours
  end

  def self.prefill(seller, tier:, starts_at: nil)
    config = TIERS[tier.to_s] or raise Error, "Unknown tier"
    valid_at = starts_at || default_start
    code = "FLASH#{config[:percent_off]}"
    Plan.new(
      tier: tier.to_s,
      percent_off: config[:percent_off],
      code:,
      valid_at:,
      expires_at: valid_at + DURATION,
      max_purchase_count: config[:max_purchase_count],
      email_subject: "48-hour sale: #{config[:percent_off]}% off everything at #{seller.display_name}",
      email_body: default_body(seller, config[:percent_off])
    )
  end

  # The seller may edit what they review (code, window start, email text, purchase limit); the
  # percent comes only from the tier, and the window length is fixed.
  def self.launch!(seller, tier:, starts_at:, code: nil, max_purchase_count: nil, email_subject: nil, email_body: nil)
    raise Error, "Flash sales are not available for this account" unless enabled_for?(seller)

    plan = prefill(seller, tier:, starts_at:)
    plan.code = code.to_s.strip.presence || plan.code
    plan.max_purchase_count = max_purchase_count.presence&.to_i || plan.max_purchase_count
    plan.email_subject = email_subject.presence || plan.email_subject
    plan.email_body = email_body.presence || plan.email_body
    validate_plan!(plan)

    offer_code = nil
    installment = nil
    ActiveRecord::Base.transaction do
      offer_code = seller.offer_codes.build(
        code: plan.code,
        universal: true,
        auto_apply: true,
        amount_percentage: plan.percent_off,
        valid_at: plan.valid_at,
        expires_at: plan.expires_at,
        max_purchase_count: plan.max_purchase_count,
        # A blank duration means "forever" on a membership and follows every renewal, while the sale
        # promises 48 hours. One cycle makes the sale price the first payment's price.
        duration_in_months: 1
      )
      raise Error, offer_code.errors.full_messages.first unless offer_code.save

      service = SaveInstallmentService.new(
        seller:,
        preview_email_recipient: seller,
        params: ActionController::Parameters.new(
          installment: {
            name: plan.email_subject,
            message: plan.email_body,
            installment_type: Installment::SELLER_TYPE,
            send_emails: true,
            shown_on_profile: false,
          },
          to_be_published_at: plan.valid_at.iso8601
        )
      )
      unless service.process
        raise Error, service.error.presence || "Could not schedule the email"
      end
      installment = service.installment
    end
    { offer_code:, installment:, plan: }
  end

  def self.validate_plan!(plan)
    now = Time.current
    raise Error, "Discount is above the #{MAX_PERCENT_OFF}% cap" if plan.percent_off > MAX_PERCENT_OFF
    raise Error, "Sale must start at least 5 minutes from now" if plan.valid_at < now + MIN_LEAD_TIME
    raise Error, "Sale must start within 14 days" if plan.valid_at > now + MAX_LEAD_TIME
    raise Error, "Sale must end after it starts and last at most 48 hours" unless plan.expires_at > plan.valid_at && plan.expires_at - plan.valid_at <= DURATION
    unless plan.max_purchase_count.positive? && plan.max_purchase_count <= MAX_PURCHASE_COUNT_CAP
      raise Error, "Purchase limit must be between 1 and #{MAX_PURCHASE_COUNT_CAP}"
    end
  end

  def self.default_body(seller, percent)
    "<p>For the next 48 hours, everything is #{percent}% off at <a href=\"#{seller.subdomain_with_protocol}\">#{ERB::Util.html_escape(seller.display_name)}</a>. The discount applies automatically at checkout.</p>"
  end

  private_class_method :validate_plan!, :default_body
end
