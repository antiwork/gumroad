# frozen_string_literal: true

# Builds a lapsed seller's comeback in one call (gp#5125): an optional seller-funded discount code
# and a DRAFT email to their audience, plus a suggested send time.
#
# The body's opening line (the real offer) and its product links are composed here, from the seller's
# own records; Ai::RelaunchEmailCopyGeneratorService writes only the middle paragraphs, and when it
# has nothing this service still produces the same draft it did before (gp#5664).
#
# It never publishes. It stores a send only when the seller names the time (`scheduled_send_at`);
# with no time it leaves a draft and suggests one, so nothing is mailed while the seller has not
# picked a moment. A schedule goes through SaveInstallmentService, the same path as the composer,
# which enqueues PublishScheduledPostJob for that time.
class RelaunchDraftService
  FEATURE = :relaunch
  DISCOUNT_PERCENTS = [0, 20, 25, 30].freeze
  DEFAULT_DISCOUNT_PERCENT = 25
  MIN_EXPIRY = 72.hours
  MAX_EXPIRY = 7.days
  SUGGESTED_SEND_HOUR = 10
  # A relaunch sale runs 72h to 7d, so a send later than this would carry a code that already ended.
  MAX_SCHEDULE_WINDOW = 30.days
  # A send time must carry its offset: Time.iso8601 reads an offset-less string in the app's
  # zone, which would mail the seller's audience hours from the moment they picked.
  ABSOLUTE_TIME = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:\d{2})\z/
  MAX_LINKED_PRODUCTS = 3
  # A send scheduled this soon after a payout-account change is refused: a taken-over account
  # changes where the money goes first and mails the audience second.
  PAYOUT_CHANGE_HOLD = 30.days
  OFFER_CODE_NAME = "Comeback sale"

  INELIGIBLE_MESSAGES = {
    payout_recently_changed: "Your payout account changed in the last #{PAYOUT_CHANGE_HOLD.in_days.to_i} days, so we can't schedule a send yet. You can still save a draft.",
    send_gate: "You need at least $#{Installment::MINIMUM_SALES_CENTS_VALUE / 100} in sales and a completed payout before you can email your audience.",
    no_published_product: "Publish a product before you relaunch.",
    no_audience: "You don't have any customers or followers to email yet.",
  }.freeze

  Result = Struct.new(:installment, :offer_code, :suggested_send_at, :scheduled_send_at, :error, :error_code, keyword_init: true) do
    def success? = error.nil?
  end

  def self.enabled_for?(seller)
    Feature.active?(FEATURE, seller)
  end

  def initialize(seller:, discount_percent: nil, expires_in_hours: nil, not_purchased_since: nil, scheduled_send_at: nil, now: Time.current)
    @seller = seller
    @discount_percent = discount_percent.presence || DEFAULT_DISCOUNT_PERCENT
    @expires_in_hours = expires_in_hours.presence || MIN_EXPIRY.in_hours.to_i
    @not_purchased_since = not_purchased_since.presence
    @scheduled_send_at = scheduled_send_at.presence
    @now = now
  end

  def process
    failure = invalid_params || ineligibility
    return failure if failure

    # Before the transaction: a model round-trip must not hold one open, and a slow or failed call
    # costs nothing but the caller's own copy.
    drafted_paragraphs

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
        return failure(:invalid_segment, "Please provide a valid date.")
      end

      if @scheduled_send_at && schedule_time.nil?
        failure(:invalid_schedule, "Please provide a valid send time in the next #{MAX_SCHEDULE_WINDOW.in_days.to_i} days.")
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
      elsif @scheduled_send_at && payout_recently_changed?
        :payout_recently_changed
      end

      failure(code, INELIGIBLE_MESSAGES.fetch(code)) if code
    end

    # Any bank account added in the window counts, live or since replaced.
    def payout_recently_changed?
      seller.bank_accounts.where(created_at: (now - PAYOUT_CHANGE_HOLD)..).exists?
    end

    def create_offer_code_and_draft
      offer_code = build_offer_code
      if offer_code && !offer_code.save
        return failure(:offer_code_invalid, offer_code.errors.full_messages.first)
      end

      # With no to_be_published_at the service saves a draft and sends nothing. With one, it stores
      # the schedule and enqueues PublishScheduledPostJob — the seller's own chosen moment.
      service = SaveInstallmentService.new(
        seller:,
        params: ActionController::Parameters.new(
          {
            installment: {
              name: subject(offer_code),
              message: message(offer_code),
              installment_type: Installment::AUDIENCE_TYPE,
              not_purchased_since: not_purchased_since_date&.iso8601,
              send_emails: true,
              shown_on_profile: false,
              shown_in_profile_sections: [],
            },
            to_be_published_at: schedule_time&.iso8601,
          }.compact
        ),
        installment: nil,
        preview_email_recipient: seller
      )
      return failure(:draft_invalid, service.error) unless service.process

      # Only a post the seller actually scheduled gets follow-ups: with no stored schedule there is
      # no send to follow up on. A failure here must not lose the draft the seller just saved, so
      # it is reported rather than raised.
      schedule_followups(service.installment) if service.installment.installment_rule&.to_be_published_at.present?

      Result.new(installment: service.installment, offer_code:, suggested_send_at:, scheduled_send_at: schedule_time)
    end

    def schedule_followups(installment)
      RelaunchFollowupScheduleService.schedule_for(installment, sale_ends_at:)
    rescue => e
      ErrorNotifier.notify(e, installment_id: installment.id)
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

    # The offer line and the product links are ours, always: the discount, its code, the end date and
    # every URL are ours to state and escape, so no model answer can change a percentage, invent a
    # deadline or smuggle markup into the draft. The model writes only the middle paragraphs of the
    # body (Ai::RelaunchEmailCopyGeneratorService), and when it has nothing the original copy stands.
    def message(offer_code)
      intro = if offer_code
        "It's been a while. Until #{sale_ends_on}, everything in my store is #{discount_percent}% off with the code <strong>#{ERB::Util.html_escape(offer_code.code)}</strong>."
      else
        "It's been a while. Here's what's in my store."
      end
      links = linked_products.map do |product|
        url = product.long_url(code: offer_code&.code)
        "<p><a href=\"#{ERB::Util.html_escape(url)}\">#{ERB::Util.html_escape(product.name)}</a></p>"
      end

      ["<p>#{intro}</p>", *drafted_paragraphs.map { |paragraph| "<p>#{ERB::Util.html_escape(paragraph)}</p>" }, links.join].join
    end

    def drafted_paragraphs
      @drafted_paragraphs ||= Ai::RelaunchEmailCopyGeneratorService.new(seller:, products: linked_products).generate || []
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

    # The seller's own send time, or nil to leave a draft. A time in the past, a time past the
    # schedule window, and anything unparseable are refused rather than quietly moved.
    def schedule_time
      return @schedule_time if defined?(@schedule_time)

      @schedule_time = parse_schedule_time
    end

    def parse_schedule_time
      return if @scheduled_send_at.nil?

      value = @scheduled_send_at.to_s
      return unless ABSOLUTE_TIME.match?(value)

      time = Time.iso8601(value)
      return if time <= now
      return if time > now + MAX_SCHEDULE_WINDOW

      time
    rescue ArgumentError
      nil
    end

    # Counted from the send the seller picked, or from the suggestion when it is still a draft.
    def sale_ends_at
      (schedule_time || suggested_send_at) + expiry
    end

    def sale_ends_on
      sale_ends_at.strftime("%B %-d")
    end

    def failure(code, message)
      Result.new(error: message, error_code: code)
    end
end
