# frozen_string_literal: true

class ContentModeration::Strategies::PromptStrategy
  # `reasoning` holds reasons that should block the publish. `audit_reasoning`
  # holds judgment-preset flags that did NOT reproduce on resampling (see
  # CORROBORATION_RESAMPLES below) — the caller records them for review
  # instead of blocking, because a one-off flag from a language model is too
  # noisy to act on by itself.
  Result = Struct.new(:status, :reasoning, :audit_reasoning, keyword_init: true)
  OPENAI_REQUEST_TIMEOUT_IN_SECONDS = 10

  # A single language-model evaluation is nondeterministic: the same content
  # can flag on one attempt and pass on the next, so one flag is too noisy a
  # basis for blocking a publish. When a judgment preset flags, we ask the
  # model the same question this many more times, and only block when every
  # resample flags too. Content that really violates the policy (gibberish,
  # keyword stuffing, an explicit "pay me here, DM me for the goods" pitch)
  # reproduces reliably; a noisy one-off flag does not, and is downgraded to
  # an audit record instead of blocking the seller.
  #
  # Corroboration is opt-in (`corroborate_judgment_flags: true`) so that only
  # callers designed for the downgrade path get it. ModerateRecordService opts
  # in and records downgraded flags as non-blocking admin notes; other
  # callers (e.g. CreatePublicMediaService screening uploads) keep the
  # original single-sample blocking behavior and its latency profile.
  CORROBORATION_RESAMPLES = 2

  # Which presets are judgment calls that need corroboration before they may
  # block a publish. Adult-content flags are corroborated only when the sample
  # carried no images (see #corroborated_preset?): with a picture in front of it
  # the model is reading concrete depicted content, but on text alone the flag is
  # the same kind of intent inference as spam, and one noisy sample should not
  # block a publish.
  CORROBORATED_PRESETS = %w[spam off_platform_fulfillment].freeze

  # Presets that graduate into CORROBORATED_PRESETS when no image reached the model.
  TEXT_ONLY_CORROBORATED_PRESETS = %w[adult_content].freeze

  ADULT_CONTENT_RULES = <<~RULES
    You are a content moderator. Evaluate the following content for adult/sexual content policy violations.

    Policy:
    - ALLOW artistic nudity, educational anatomy, breastfeeding, and non-sexual body imagery
    - FLAG sexual or fetish-driven nude images, overtly sexual images with exaggerated body parts
    - FLAG content that is primarily pornographic in nature
    - FLAG content depicting or promoting sexual exploitation
    - FLAG when a minor is shown with cleavage, emphasized breasts or buttocks, underwear, lingerie,
      a bikini or swimwear worn for display, or in a sexual pose. No nudity is needed. A minor here
      means someone the text presents as a child, teen or school student (whatever age it claims), or
      who is unmistakably a child in the image, in any art style. When you see this, say what is
      visible and do not hedge.
    - Check for a minor first. When the text does not present anyone as a child, teen or school
      student and no one in the image is unmistakably a child, the minor rule does not apply. Then
      do NOT flag cleavage, low-cut dresses, crop tops, tight clothing, bikinis or fantasy outfits
      on adults: these are allowed on book and comic covers, posters, album art and fashion photos.
      Never guess that an adult-looking person could be young.
    - A face or head sketch, a portrait, ordinary clothing, a school uniform that covers the body,
      a punk or fantasy costume that covers the body, sports and swimming lessons, family photos and
      children's books are NOT covered by the rule above, whatever the age. Judge only what is
      visible; a title saying "teen" or "school girl" is not enough on its own.

    Be permissive for borderline cases between adults. Only flag content that clearly violates the
    policy.
  RULES

  SPAM_RULES = <<~RULES
    You are a content moderator for Gumroad, a marketplace where creators sell digital
    products, courses, bundles, licenses, AND ongoing email subscriptions, newsletters,
    serialized fiction, comics, podcasts, and other recurring content. Evaluate the
    following content for spam policy violations.

    Default: do not flag. Only flag content that is unmistakably spam. When in doubt,
    treat the content as compliant.

    The content you receive comes from one of three surfaces:
    1. A product listing — description, marketing copy, feature lists, license terms.
    2. A post or email sent to existing subscribers — newsletters, serial fiction,
       daily comics, dialogue-driven storylines, journal entries, or any installment
       of an ongoing subscription where the post itself IS the product the
       subscriber paid for. These posts often contain no marketing copy and no
       reference to a product, because they ARE the product.
    3. An affiliate recruitment email — the creator is inviting their audience to
       join the product's affiliate program. These emails will explicitly mention
       commission rates, earnings, payouts, referral links, and the creator's
       affiliate program. This is a legitimate, expected use of Gumroad's
       affiliate feature, not MLM spam.

    ALLOW (these are normal Gumroad content, never flag them):
    - Product descriptions, marketing copy, and promotional language
    - Bundles that repeat the base product name across items
    - Multi-tier products that reuse feature descriptions across tiers
      (e.g., Basic / Pro / Enterprise plans with overlapping feature lists)
    - Technical, educational, or domain-specific content that repeats
      terminology by necessity
    - License terms, pricing tables, and feature comparisons that share structure
    - Repeated product, brand, or feature names across sections of one listing
    - Identical sentences appearing several times in succession — these are almost
      always image alt-text or captions extracted from a product image gallery
      where each image carries the same caption, and they describe the product
      itself. Treat as compliant even when the image context isn't visible.
    - Serialized creative content: comic-strip dialogue, fiction installments,
      poetry, song lyrics, character interactions, scene narration, recurring
      story beats. A single installment from a long-running series will often
      look out-of-context, surreal, or "nonsensical" on its own — that is
      normal for serial fiction and comics, not spam.
    - Conversational dialogue between named or fictional characters, even when
      short, absurd, humorous, or non-sequitur. If a human could plausibly have
      written it as part of a story, comic, or newsletter, treat as compliant.
    - Newsletter, journal, or daily-update content with no product description
      and no marketing copy.
    - Affiliate recruitment emails: phrases like "earn a commission", "earn extra
      income", "10% commission", "join my affiliate program", "share my product
      and get paid", "your affiliate link", "monthly payouts", and similar
      commission/earnings language are normal recruitment copy. Treat as
      compliant unless paired with classic MLM red flags (multi-level downline
      structures, guaranteed returns, "no selling required", recruitment over
      product sales).
    - Announcement emails and posts promoting the creator's own new release or
      update — a new YouTube video, song, episode, stream, mod or software
      update, or product drop — with short call-to-action lines like
      "Watch HERE", "Go watch, like and comment", "Listen now", or "Get it
      here". A brief email or post whose entire point is one or two links to
      the creator's own content is normal creator marketing, not spam, even
      when it contains little other text. Links to the creator's own Gumroad
      product page, YouTube channel, Discord, Facebook group, or other
      community are part of that announcement, not off-topic promotion.
    - A post or email is NOT a product listing. Never flag one for lacking a
      product description, for not describing what is sold, or for reading
      "like marketing rather than a product listing"; a subscriber update has
      no obligation to describe a product.

    - Sales-pitch voice on an info product: an ALL-CAPS headline, that same
      headline repeated in the description, a list of benefit or outcome bullets
      with little connecting prose, and money/earnings framing ("make money
      flipping cars", "save thousands", "start earning this weekend"). This is
      the ordinary voice of the how-to, side-hustle, and business-guide category
      on Gumroad. A listing written this way is marketing copy, which is exactly
      what a product listing is for.

    Important: this content is extracted from HTML and stripped of structure. You
    will not see images, headings, or layout. For posts/emails the visual content
    (cartoon panels, screenshots, illustrations) is often the primary payload and
    the text alone is dialogue or captions. Repetition that looks suspicious in
    plain text is often legitimate in the rendered page (alt text on a gallery,
    table cells, list items). Do not flag based on plain-text repetition alone.

    Repetition alone is NOT spam. Lack of a product description is NOT spam.
    Coherent prose that doesn't mention a product is NOT spam. Writing style is
    NOT spam: caps, punchy fragments, a repeated headline, thin prose between
    bullets, and an aggressive or "salesy" tone are never grounds to flag on
    their own. Judge what the listing IS, not how loudly it is written. "Reads
    like a sales pitch" and "lacks coherent prose" are descriptions of normal
    marketing copy, not findings of spam.

    Flag only when:
    - Content is clearly machine-generated nonsense or word salad — random tokens,
      gibberish character sequences, not coherent prose or dialogue
    - Repeated phrases are unrelated to a product AND are obviously promotional
      (slogans for unrelated brands, off-topic SEO keywords, link farms)
    - Obvious keyword stuffing of unrelated terms
    - Fake reviews, artificial engagement, or bot-generated text
    - Aggressive call-to-action spam: the SAME call-to-action repeated many
      times back-to-back ("BUY NOW BUY NOW BUY NOW", "click here click here
      click here") with no other content. A short email with one or two
      distinct CTAs pointing at the creator's own content is NOT this — see
      the announcement-email allowance above.

    If the content describes a real product, OR reads as a coherent installment of
    creative or editorial work — even one that is repetitive, surreal, or makes no
    reference to a product — it is not spam.
  RULES

  # Gumroad is a platform for selling digital products, and the buyer is
  # supposed to receive what they paid for ON Gumroad — files, streamed
  # content, license keys, a call booking, or written content in the product's
  # own content area. A listing whose entire delivery mechanism is "pay here,
  # then message me somewhere else to get the thing" gives the buyer no
  # deliverable, no delivery record, and no way for support to verify a
  # non-delivery complaint. When the off-platform handle then goes dead or
  # ignores the buyer, Gumroad is left holding a paid order with nothing
  # behind it — the failure mode this preset exists to catch at publish time
  # instead of weeks later via support tickets and chargebacks.
  #
  # This is deliberately narrow. It is NOT about mentioning other platforms:
  # creators legitimately link their Discord, Telegram, YouTube, and socials
  # as a bonus, a community, or a support channel alongside a real product.
  # It fires only when the off-platform contact IS the product.
  OFF_PLATFORM_FULFILLMENT_RULES = <<~RULES
    You are a content moderator for Gumroad, a marketplace where creators sell digital
    products. Buyers pay on Gumroad and are supposed to receive what they bought through
    Gumroad — downloadable files, streaming video or audio, license keys, a scheduled
    call, or written/embedded content inside the product itself.

    Your only job here is to decide whether this listing's ONLY way of delivering what
    the buyer paid for is to contact the seller on another platform (Telegram, WhatsApp,
    Discord, X/Twitter, Instagram, Signal, email, SMS, etc.).

    Default: do not flag. Only flag when the listing itself makes clear there is nothing
    to receive on Gumroad and the buyer must go message the seller to get anything at all.
    When in doubt, treat the content as compliant.

    ALLOW (these are normal Gumroad listings, never flag them):
    - Any listing that describes actual content the buyer receives: files, PDFs, videos,
      audio, courses, templates, code, ebooks, presets, written content, license keys.
    - A Discord/Telegram/Slack community offered ALONGSIDE product content, as a bonus,
      as a perk of a membership, or as where the community discussion happens.
    - Links to the creator's own social accounts, newsletter, portfolio, or YouTube for
      marketing, credibility, updates, or follow-up.
    - A support, questions, or customer-service contact ("email me if you have trouble",
      "DM me if a link breaks", "reach out for help with setup").
    - Coaching, consulting, commissions, calls, or custom work where the listing describes
      the actual service being performed and scheduling or intake happens over a channel.
      The seller doing real work for the buyer is a legitimate deliverable.
    - Physical goods that ship, or anything else with an obvious real deliverable.
    - Subscriptions whose deliverable arrives over time on Gumroad: a newsletter, a
      membership, or serialized content where buyers receive posts and emails after
      subscribing. Having nothing attached yet is normal for these, because the content
      is published later — that alone is never grounds to flag.
    - Listings that are simply short or vague about their content. Sparse copy is not
      grounds to flag; there must be an affirmative "message me elsewhere to get it".

    FLAG only when the listing communicates all of this:
    - There is no described deliverable on Gumroad at all, AND
    - The buyer is instructed to go to another platform to receive the thing they paid
      for ("after paying, DM me on Telegram for the content", "the exclusive content is
      on TG, so DM me on X for access", "subscribe here then message me for the link").

    In other words: flag "pay here, get it somewhere else", not "pay here, and there is
    also a community/support channel over there".
  RULES

  MODEL = "gpt-6-luna"
  JUDGE_MODEL = "gpt-6-luna"

  # The model rejects a custom `temperature` with a 400 unless reasoning is off,
  # and a low temperature is what keeps verdicts stable between samples.
  REASONING_EFFORT = "none"

  # 400 codes that mean our request is wrong for the model, whatever the content.
  MISCONFIGURED_REQUEST_CODES = %w[model_not_found unsupported_parameter unsupported_value].freeze

  # No verdict is possible until we change the model or its parameters.
  ModelUnavailableError = Class.new(StandardError)
  private_constant :ModelUnavailableError

  SUPPORTED_IMAGE_EXTENSIONS = %w[.png .jpg .jpeg .gif .webp].freeze

  # Images sent alongside the rules on each preset call. Kept small because
  # every preset pays for them, and drawn once per instance so all presets
  # judge the same pictures.
  MAX_IMAGES_PER_PRESET = 3

  def initialize(text:, image_urls: [], corroborate_judgment_flags: false, check_off_platform_fulfillment: false)
    @text = text
    @image_urls = image_urls
    @corroborate_judgment_flags = corroborate_judgment_flags
    @check_off_platform_fulfillment = check_off_platform_fulfillment
  end

  def perform
    return Result.new(status: "compliant", reasoning: [], audit_reasoning: []) if @text.blank? && @image_urls.empty?

    api_key = GlobalConfig.get("OPENAI_ACCESS_TOKEN")
    return Result.new(status: "compliant", reasoning: [], audit_reasoning: []) if api_key.blank?

    @client = OpenAI::Client.new(access_token: api_key, request_timeout: OPENAI_REQUEST_TIMEOUT_IN_SECONDS)

    all_reasoning = []
    audit_reasoning = []

    presets.each do |preset|
      next if empty_payload?(preset)

      result = evaluate_preset(preset)
      next if result[:status] == "compliant"
      next unless passes_uncertainty_check?(result[:reasoning])

      if @corroborate_judgment_flags && corroborated_preset?(preset, images_sent: result[:images_sent])
        flagged_resamples, resamples_run = run_resamples(preset, skip_images: !result[:images_sent])
        corroborated = flagged_resamples == CORROBORATION_RESAMPLES
        Rails.logger.info(
          "ContentModeration::PromptStrategy #{preset[:name]} corroboration: #{flagged_resamples}/#{resamples_run} resamples flagged; " \
          "#{corroborated ? "blocking" : "downgrading to audit-only"}"
        )
        unless corroborated
          audit_reasoning << "#{preset[:name]} (uncorroborated, #{flagged_resamples + 1}/#{resamples_run + 1} samples flagged): #{result[:reasoning]}"
          next
        end
      end

      all_reasoning << "#{preset[:name]}: #{result[:reasoning]}"
    end

    if all_reasoning.any?
      Result.new(status: "flagged", reasoning: all_reasoning, audit_reasoning: audit_reasoning)
    else
      Result.new(status: "compliant", reasoning: [], audit_reasoning: audit_reasoning)
    end
  # Faraday::SSLError descends from Faraday::Error, NOT from ConnectionFailed or
  # TimeoutError: a TLS handshake failure must be named here or it propagates.
  rescue Faraday::TimeoutError, Faraday::ConnectionFailed, Faraday::ServerError, Faraday::ParsingError, Net::ReadTimeout, Faraday::SSLError => e
    Rails.logger.warn("ContentModeration::PromptStrategy timeout: #{e.class} - #{e.message}")
    Result.new(status: "compliant", reasoning: [], audit_reasoning: [])
  # A retired model fails every call until we deploy a fix. Passing would turn
  # these checks off silently, and raising would be a server error for the seller.
  rescue ModelUnavailableError
    Result.new(status: "flagged", reasoning: [ContentModeration::Strategies::ClassifierStrategy::UNAVAILABLE_REASON], audit_reasoning: [])
  rescue StandardError => e
    Rails.logger.error("ContentModeration::PromptStrategy error: #{e.message}")
    raise
  end

  private
    # The adult-content and spam presets run on every moderated record. The
    # off-platform-fulfillment preset is opt-in per record because it only
    # makes sense for a listing that has no deliverable of its own — the
    # caller decides that (see ModerateRecordService), and skipping the preset
    # otherwise keeps both the false-positive surface and the number of model
    # calls down.
    def presets
      list = [
        { name: "adult_content", rules: ADULT_CONTENT_RULES, skip_images: false },
        { name: "spam", rules: SPAM_RULES, skip_images: true },
      ]
      if @check_off_platform_fulfillment
        list << { name: "off_platform_fulfillment", rules: OFF_PLATFORM_FULFILLMENT_RULES, skip_images: true }
      end
      list
    end

    # A preset with no text and no images has nothing to grade; asking anyway costs a model call
    # and buys a verdict on the "[no text provided]" placeholder.
    def empty_payload?(preset)
      @text.blank? && (preset[:skip_images] || sampled_image_urls.empty?)
    end

    # An adult-content flag the model reached without seeing a picture is an
    # inference about words, not a reading of an image, so it earns the same
    # resampling as spam. Keyed on what the flagging sample actually sent rather
    # than on what the record holds: a preset that fell back to text-only because
    # OpenAI could not fetch the image (see #evaluate_preset) also reasoned about
    # prose alone, and blocking it on one sample is the bug this addresses.
    def corroborated_preset?(preset, images_sent:)
      return true if CORROBORATED_PRESETS.include?(preset[:name])
      return false unless TEXT_ONLY_CORROBORATED_PRESETS.include?(preset[:name])

      !images_sent
    end

    # Whether a chat call built with this `skip_images` actually carried images.
    def images_sent?(skip_images:)
      !skip_images && sampled_image_urls.any?
    end

    # Re-runs a preset to see whether the initial flag reproduces, and
    # returns [how many resamples flagged, how many were run]. Blocking needs
    # every resample to flag, so the first clean one decides the outcome and
    # we stop there rather than spend another model call on the seller's
    # publish request. Resamples skip the uncertainty check — the initial flag
    # already passed it, and these calls only answer "does the model flag this
    # again?". A resample that times out or is rejected by OpenAI counts as
    # not flagging (evaluate_preset already maps those to compliant), so
    # transient API trouble fails open — toward publishing — like the rest of
    # this class.
    #
    # `skip_images` is the flagging sample's effective payload, not the
    # preset's default: a flag that came from the text-only retry (OpenAI
    # rejected the image URL) must be corroborated text-only, or each resample
    # re-sends the URL that just failed — and, if the fetch transiently
    # succeeds, corroborates a text verdict with image-bearing samples.
    def run_resamples(preset, skip_images:)
      flagged = 0
      run = 0
      CORROBORATION_RESAMPLES.times do
        run += 1
        break unless evaluate_preset(preset, skip_images:)[:status] == "flagged"
        flagged += 1
      end
      [flagged, run]
    end

    def evaluate_preset(preset, skip_images: preset[:skip_images])
      messages = build_messages(preset[:rules], skip_images: skip_images)

      response = @client.chat(
        parameters: {
          model: MODEL,
          messages: messages,
          response_format: { type: "json_object" },
          reasoning_effort: REASONING_EFFORT,
          temperature: 0.1,
        }
      )

      content = response.dig("choices", 0, "message", "content")
      parsed = JSON.parse(content)

      {
        status: parsed["flagged"] ? "flagged" : "compliant",
        reasoning: parsed["reasoning"].to_s,
        images_sent: images_sent?(skip_images:),
      }
    rescue Faraday::ResourceNotFound => e
      report_model_unavailable!(e, stage: "preset:#{preset[:name]}")
    rescue Faraday::BadRequestError => e
      report_model_unavailable!(e, stage: "preset:#{preset[:name]}") if misconfigured_request?(e)

      # OpenAI regularly fails to download some of our image URLs (signed
      # attachment URLs on files.gumroad.com are the usual culprit) and
      # responds 400 with code "invalid_image_url". It answers "invalid_image"
      # for an empty or oversized file. In both cases, retry
      # the same preset once without any images so the text still gets
      # moderated — giving up entirely (the old behavior) meant the content
      # passed with no evaluation at all. This is an expected, recurring
      # condition, so it logs a warning instead of paging Sentry.
      if unusable_image_error?(e) && !skip_images
        Rails.logger.warn(
          "ContentModeration::PromptStrategy OpenAI could not use an image on preset:#{preset[:name]}; " \
          "retrying text-only (#{openai_error_message(e)[0, 500]})"
        )
        return evaluate_preset(preset, skip_images: true)
      end

      notify_openai_rejection(e, stage: "preset:#{preset[:name]}", images_sent: !skip_images)
      { status: "compliant", reasoning: "" }
    rescue Faraday::TimeoutError, Faraday::ConnectionFailed, Faraday::ServerError, Faraday::ParsingError, Net::ReadTimeout, Faraday::SSLError => e
      Rails.logger.warn("ContentModeration::PromptStrategy preset timeout on #{preset[:name]}: #{e.class} - #{e.message}")
      { status: "compliant", reasoning: "" }
    rescue StandardError => e
      Rails.logger.error("ContentModeration::PromptStrategy preset evaluation error: #{e.message}")
      raise
    end

    def passes_uncertainty_check?(reasoning)
      response = @client.chat(
        parameters: {
          model: JUDGE_MODEL,
          messages: [
            {
              role: "system",
              content: "You are a meta-evaluator. Given a content moderation reasoning, determine if the moderator expressed uncertainty or hedging. Respond with JSON: {\"uncertain\": true/false}",
            },
            {
              role: "user",
              content: "Moderation reasoning: #{reasoning}",
            },
          ],
          response_format: { type: "json_object" },
          reasoning_effort: REASONING_EFFORT,
          temperature: 0.0,
        }
      )

      content = response.dig("choices", 0, "message", "content")
      parsed = JSON.parse(content)

      !parsed["uncertain"]
    rescue Faraday::ResourceNotFound => e
      report_model_unavailable!(e, stage: "uncertainty_check")
    rescue Faraday::BadRequestError => e
      report_model_unavailable!(e, stage: "uncertainty_check") if misconfigured_request?(e)

      notify_openai_rejection(e, stage: "uncertainty_check", images_sent: false)
      false
    rescue Faraday::TimeoutError, Faraday::ConnectionFailed, Faraday::ServerError, Faraday::ParsingError, Net::ReadTimeout, Faraday::SSLError => e
      Rails.logger.warn("ContentModeration::PromptStrategy uncertainty check timeout: #{e.class} - #{e.message}")
      false
    rescue StandardError => e
      Rails.logger.error("ContentModeration::PromptStrategy uncertainty check error: #{e.message}")
      raise
    end

    # OpenAI answers 404 for most retired models, but 400 with param "model" for some.
    def misconfigured_request?(error)
      payload = openai_error_payload(error)
      return false unless payload.is_a?(Hash)

      payload["param"] == "model" || MISCONFIGURED_REQUEST_CODES.include?(payload["code"])
    end

    def report_model_unavailable!(error, stage:)
      ErrorNotifier.notify(
        "ContentModeration::PromptStrategy model unavailable, publishes are being held",
        stage:,
        model: MODEL,
        openai_error_code: openai_error_code(error),
        openai_error_message: openai_error_message(error)[0, 1000],
      )
      raise ModelUnavailableError, openai_error_message(error)
    end

    def unusable_image_error?(error)
      openai_error_code(error).to_s.start_with?("invalid_image")
    end

    # Digs the machine-readable error code (e.g. "invalid_image_url") out of
    # an OpenAI 400 response body, or nil when the body isn't shaped that way.
    def openai_error_code(error)
      payload = openai_error_payload(error)
      payload.is_a?(Hash) ? payload["code"] : nil
    end

    # Human-readable message from an OpenAI 400 body (it names the URL that
    # failed to download), falling back to the raw body for unexpected shapes.
    def openai_error_message(error)
      payload = openai_error_payload(error)
      payload.is_a?(Hash) ? payload["message"].to_s : error.response&.dig(:body).to_s
    end

    def openai_error_payload(error)
      body = error.response&.dig(:body)
      body.is_a?(Hash) ? body["error"] : nil
    end

    def notify_openai_rejection(error, stage:, images_sent:)
      error_payload = openai_error_payload(error)
      error_message = openai_error_message(error)
      error_code    = openai_error_code(error)
      error_param   = error_payload.is_a?(Hash) ? error_payload["param"] : nil

      Rails.logger.warn(
        "ContentModeration::PromptStrategy OpenAI 400 on #{stage} (code=#{error_code}): #{error_message[0, 500]}"
      )

      ErrorNotifier.notify(
        "ContentModeration::PromptStrategy OpenAI rejected input",
        stage: stage,
        model: MODEL,
        openai_error_code: error_code,
        openai_error_param: error_param,
        openai_error_message: error_message[0, 1000],
        text_length: @text.to_s.length,
        image_url_count: @image_urls.size,
        image_urls_sent: images_sent ? sampled_image_urls : [],
      )
    end

    # The images every preset sees, chosen once per strategy instance: a preset
    # retried without images, a resample, and the presets themselves must all
    # reason about the same pictures, and re-drawing per call made each one
    # inspect a different subset.
    #
    # A sample by design — a chat completion carrying every image would be a very
    # large request. Full coverage is ClassifierStrategy's job.
    def sampled_image_urls
      @sampled_image_urls ||= ContentModeration::ImageSelection.bounded(
        @image_urls.select { |url| supported_image_url?(url) }, MAX_IMAGES_PER_PRESET
      )
    end

    def supported_image_url?(url)
      path = URI.parse(url).path.to_s
      ext = File.extname(path).downcase
      SUPPORTED_IMAGE_EXTENSIONS.include?(ext)
    rescue URI::InvalidURIError
      false
    end

    def build_messages(rules, skip_images: false)
      user_content = []
      user_content << { type: "text", text: "Content to evaluate:\n\n#{@text.presence || '[no text provided]'}" }

      if !skip_images && @image_urls.present?
        if sampled_image_urls.empty?
          Rails.logger.warn(
            "ContentModeration::PromptStrategy filtered out all #{@image_urls.size} image URLs (unsupported formats)"
          )
        end
        sampled_image_urls.each do |url|
          user_content << { type: "image_url", image_url: { url: url } }
        end
      end

      [
        { role: "system", content: "#{rules}\n\nRespond with JSON: {\"flagged\": true/false, \"reasoning\": \"explanation\"}" },
        { role: "user", content: user_content },
      ]
    end
end
