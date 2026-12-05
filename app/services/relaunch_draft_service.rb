# frozen_string_literal: true

# Builds a lapsed seller's comeback in one call (gp#5125): an optional seller-funded discount code
# and a DRAFT email to their audience, plus a suggested send time.
#
# It never publishes or schedules. Scheduling a post enqueues PublishScheduledPostJob, which mails
# the audience without the seller looking at it; the seller sends from the composer instead.
class RelaunchDraftService
  FEATURE = :relaunch
  DISCOUNT_PERCENTS = [0, 20, 25, 30].freeze
  DEFAULT_DISCOUNT_PERCENT = 25
  MIN_EXPIRY = 72.hours
  MAX_EXPIRY = 7.days
  SUGGESTED_SEND_HOUR = 10
  MAX_LINKED_PRODUCTS = 3
  OFFER_CODE_NAME = "Comeback sale"

  INELIGIBLE_MESSAGES = {
    send_gate: "You need at least $#{Installment::MINIMUM_SALES_CENTS_VALUE / 100} in sales and a completed payout before you can email your audience.",
    no_published_product: "Publish a product before you relaunch.",
    no_audience: "You don't have any customers or followers to email yet.",
  }.freeze

  Result = Struct.new(:installment, :offer_code, :suggested_send_at, :error, :error_code, keyword_init: true) do
    def success? = error.nil?
  end

  def self.enabled_for?(seller)
    Feature.active?(FEATURE, seller)
  end

  def initialize(seller:, discount_percent: nil, expires_in_hours: nil, not_purchased_since: nil, now: Time.current)
    @seller = seller
    @discount_percent = discount_percent.presence || DEFAULT_DISCOUNT_PERCENT
    @expires_in_hours = expires_in_hours.presence || MIN_EXPIRY.in_hours.to_i
    @not_purchased_since = not_purchased_since.presence
    @now = now
  end

  def process
    failure = invalid_params || ineligibility
    return failure if failure

    result = nil
    ActiveRecord::Base.transaction do
      result = create_offer_code_and_draft
      raise ActiveRecord::Rollback unless result.success?
    end
    result
  end

  private
    attr_reader :seller, :now

    def invalid_params
      unless DISCOUNT_PERCENTS.include?(discount_percent)
        return failure(:invalid_discount, "Pick a discount of #{DISCOUNT_PERCENTS.to_sentence(last_word_connector: " or ", two_words_connector: " or ")} percent.")
      end

      if expiry.nil? || expiry < MIN_EXPIRY || expiry > MAX_EXPIRY
        return failure(:invalid_expiry, "The sale has to run for between #{MIN_EXPIRY.in_hours.to_i} hours and #{MAX_EXPIRY.in_days.to_i} days.")
      end

      if @not_purchased_since && not_purchased_since_date.nil?
        failure(:invalid_segment, "Please provide a valid date.")
      end
    end

    # The existing send gate, unchanged, plus something to sell and someone to tell.
    def ineligibility
      code = if !seller.eligible_to_send_emails?
        :send_gate
      elsif published_products.none?
        :no_published_product
      elsif !seller.audience_members.exists?
        :no_audience
      end

      failure(code, INELIGIBLE_MESSAGES.fetch(code)) if code
    end

    def create_offer_code_and_draft
      offer_code = build_offer_code
      if offer_code && !offer_code.save
        return failure(:offer_code_invalid, offer_code.errors.full_messages.first)
      end

      # No publish or to_be_published_at, so the service saves a draft and sends nothing.
      service = SaveInstallmentService.new(
        seller:,
        params: ActionController::Parameters.new(
          installment: {
            name: subject(offer_code),
            message: message(offer_code),
            installment_type: Installment::AUDIENCE_TYPE,
            not_purchased_since: not_purchased_since_date&.iso8601,
            send_emails: true,
            shown_on_profile: false,
            shown_in_profile_sections: [],
          }
        ),
        installment: nil,
        preview_email_recipient: seller
      )
      return failure(:draft_invalid, service.error) unless service.process

      Result.new(installment: service.installment, offer_code:, suggested_send_at:)
    end

    # A plain shop-wide code, valid from now so an early send still works. Not auto_apply: that
    # would discount the whole shop at a set time whether or not the seller ever sends the email.
    # The links in the draft carry the code instead.
    def build_offer_code
      return if discount_percent.zero?

      seller.offer_codes.build(
        name: OFFER_CODE_NAME,
        code: unused_code,
        amount_percentage: discount_percent,
        universal: true,
        valid_at: now,
        expires_at: sale_ends_at
      )
    end

    def unused_code
      code = "comeback#{discount_percent}"
      return code unless seller.offer_codes.alive.universal.exists?(code:)

      "#{code}-#{SecureRandom.alphanumeric(6).downcase}"
    end

    # Placeholder copy the seller edits in the composer.
    def subject(offer_code)
      offer_code ? "#{discount_percent}% off everything until #{sale_ends_on}" : "It's been a while"
    end

    def message(offer_code)
      intro = if offer_code
        "It's been a while. Until #{sale_ends_on}, everything in my store is #{discount_percent}% off with the code <strong>#{offer_code.code}</strong>."
      else
        "It's been a while. Here's what's in my store."
      end
      links = linked_products.map do |product|
        url = product.long_url(code: offer_code&.code)
        "<p><a href=\"#{ERB::Util.html_escape(url)}\">#{ERB::Util.html_escape(product.name)}</a></p>"
      end

      "<p>#{intro}</p>#{links.join}"
    end

    def published_products
      seller.products.alive.not_archived.not_draft
    end

    def linked_products
      published_products.order(id: :desc).limit(MAX_LINKED_PRODUCTS)
    end

    def discount_percent
      @parsed_discount_percent ||= Integer(@discount_percent.to_s, 10, exception: false)
    end

    def expiry
      hours = Integer(@expires_in_hours.to_s, 10, exception: false)
      hours&.hours
    end

    def not_purchased_since_date
      Date.iso8601(@not_purchased_since.to_s)
    rescue Date::Error
      nil
    end

    # Tomorrow morning in the seller's timezone. Returned, not stored: see the class comment.
    def suggested_send_at
      @suggested_send_at ||= now.in_time_zone(seller.timezone).tomorrow.change(hour: SUGGESTED_SEND_HOUR)
    end

    def sale_ends_at
      suggested_send_at + expiry
    end

    def sale_ends_on
      sale_ends_at.strftime("%B %-d")
    end

    def failure(code, message)
      Result.new(error: message, error_code: code)
    end
end
