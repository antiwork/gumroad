# frozen_string_literal: true

# Builds the channel picker for a published product: the latest action per live
# channel (copy derived only from the product's own name and description, never
# invented claims), plus the disabled "Coming soon" channels.
class Marketing::Recommendations
  SENTENCE_BOUNDARY = /(?<=[.!?])\s+/
  EMAIL_GATE_ERROR = "email_eligibility_not_met"

  def initialize(product:, seller:)
    @product = product
    @seller = seller
  end

  def call = Marketing::Channel::ALL.keys.map { entry_for(_1) }

  # Opens a new post on a channel whose last one is finished. Reading the card never does
  # this: a finished post replaced by a fresh draft on reload invites a duplicate.
  # `previous_id` is the finished action the seller decided on; a newer one refuses the start,
  # since another tab may already have posted. The lock makes that check and the new row one step.
  def start(channel, previous_id: nil)
    product.with_lock do
      if previous_id && Marketing::Action.latest_for(user: seller, link: product, channel:)&.external_id != previous_id
        raise Marketing::Action::ConfirmationChanged, "There is a newer post on this channel. Check it before you post again."
      end

      action_for(channel, start_new: true)
    end
    entry_for(channel)
  end

  def entry_for(channel)
    live = Marketing::Channel.live?(channel, seller)
    entry = { channel:, label: Marketing::Channel::ALL.fetch(channel)[:label], live: }
    return entry unless live

    entry.merge(send(:"#{channel}_entry"))
  end

  def self.copy_for(product)
    name = product.name.to_s.squish
    sentence = product.plaintext_description.split(SENTENCE_BOUNDARY).first.to_s.squish
    # Descriptions often open with the product's own name, and prefixing it again reads as a
    # glitch in the draft the seller is about to publish.
    copy = if sentence.blank?
      name
    elsif opens_with?(sentence, name)
      sentence
    else
      "#{name}: #{sentence}"
    end
    copy.truncate(Marketing::Action::MAX_COPY_LENGTH, separator: " ")
  end

  # A word merely starting with the name ("Gum" in "Gumroad") is not the name being repeated, but a
  # name-only sentence is — the end of the string is a boundary too.
  def self.opens_with?(sentence, name)
    return false if name.blank? || !sentence.downcase.start_with?(name.downcase)

    rest = sentence[name.length..].to_s
    rest.empty? || rest.match?(/\A[^\p{Alnum}]/)
  end

  private
    attr_reader :product, :seller

    # Returns the seller to this product's Share tab after reconnecting, not to Settings.
    def marketing_connect_path
      Rails.application.routes.url_helpers.settings_social_connections_path(
        social_connect_origin: "marketing", social_connect_product: product.unique_permalink)
    end

    def x_entry
      seller.reload
      action = action_for("x")
      # Keep the displayed account and token on the same snapshot through serialization.
      action.user = seller
      {
        connected: seller.twitter_oauth_token.present? && seller.twitter_oauth_secret.present?,
        handle: seller.twitter_handle,
        connect_path: marketing_connect_path,
        intent_url: action.x_intent_url,
        action:,
      }
    end

    def instagram_entry
      identity = seller.reload.instagram_identity
      action = action_for("instagram")
      action.user = seller
      action.link = product
      # A missing cover is cleared here once the seller adds one, so the card stops asking for it.
      has_image = action.instagram_image.available?
      action.update!(error_code: nil) if has_image && action.error_code == Marketing::Action::INSTAGRAM_IMAGE_MISSING
      {
        connected: identity.present? && identity.can_publish?,
        handle: identity&.handle,
        connect_path: marketing_connect_path,
        has_image:,
        action:,
      }
    end

    # Prepares the draft the seller sends from the Emails tab. A seller who cannot email
    # yet gets the reason the draft is missing rather than a draft they cannot send.
    def email_entry
      action = action_for("email")
      launch_email = Marketing::LaunchEmail.new(product:, seller:, utm_link: action.utm_link)
      counts = launch_email.recipient_counts

      unless seller.eligible_to_send_emails?
        action.error_code = EMAIL_GATE_ERROR
        action.mark_blocked! unless action.blocked?

        return { eligible: false, blocked_reason: email_blocked_reason, requirements: email_requirements,
                 counts:, draft: nil, action: }
      end

      if action.blocked?
        # Cleared with the block: the recorded reason no longer describes this seller.
        action.error_code = nil
        action.clear_block!
      end
      draft = launch_email.installment
      # Nothing reports back from the Emails tab, so the seller's own scheduling or sending
      # is what closes this action out, read off the Installment on the next look.
      action.approve! if action.recommended? && draft.present? && email_state(draft) != "draft"

      { eligible: true, blocked_reason: nil, requirements: email_requirements, counts:,
        declined: launch_email.declined?, draft: email_draft_payload(draft), action: }
    end

    def email_requirements
      { sales_cents_total: seller.sales_cents_total,
        min_sales_cents_required: Installment::MINIMUM_SALES_CENTS_VALUE }
    end

    def email_blocked_reason
      return "Your account can't send emails while it's suspended." if seller.suspended?

      "You can email your customers once you've made at least " \
        "#{Money.from_cents(Installment::MINIMUM_SALES_CENTS_VALUE).format(no_cents: true)} in sales and received a payout."
    end

    def email_draft_payload(installment)
      return if installment.nil?

      {
        id: installment.external_id,
        subject: installment.name,
        state: email_state(installment),
        edit_url: Rails.application.routes.url_helpers.edit_email_path(installment.external_id),
      }
    end

    def email_state(installment) = installment.delivery_state

    def action_for(channel, start_new: false)
      return @actions[channel] if (@actions ||= {}).key?(channel)

      latest = Marketing::Action.latest_for(user: seller, link: product, channel:) unless channel == "email"
      # Read before closing an abandoned claim, so its unknown result is shown before a new post can start.
      finished = latest&.terminal?
      latest.close_abandoned_claim! if latest&.queued?
      return @actions[channel] = latest if latest && !(finished && start_new)

      @actions[channel] = Marketing::Action.find_or_create_open!(user: seller, link: product, channel:) do |action|
        action.copy = latest&.copy || self.class.copy_for(product)
        action.utm_link = launch_utm_link(channel)
      end
    end

    # One tagged link per channel, so the seller's analytics can tell the launch email's clicks
    # from the post's. They share `utm_campaign`, so the launch still reads as one campaign.
    def launch_utm_link(channel)
      attrs = { seller:, target_resource_type: "product_page", target_resource_id: product.id,
                utm_source: channel, utm_medium: channel == "email" ? "email" : "social",
                utm_campaign: "launch" }
      UtmLink.alive.find_by(attrs) || UtmLink.create!(attrs.merge(title: "#{product.name} — #{channel} launch"))
    end
end
