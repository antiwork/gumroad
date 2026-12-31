# frozen_string_literal: true

require "spec_helper"

describe PostResendApi, :freeze_time do
  include Rails.application.routes.url_helpers

  before do
    @seller = create(:named_user)
    @post = create(:audience_installment, name: "post title", message: "post body", seller: @seller)
    described_class.mails.clear
  end

  def send_emails(**args) = described_class.new(post: @post, **args).send_emails
  def send_default_email = send_emails(recipients: [{ email: "c1@example.com" }])
  def sent_emails = described_class.mails
  def sent_email = sent_emails["c1@example.com"]
  def sent_email_content = sent_email[:content]
  def html_doc(content) = Nokogiri::HTML(content)
  def body_plaintext(content) = html_doc(content).at_xpath("//body").text.strip
  # def body_plaintext(content) = html_doc(content).text.strip

  describe "Premailer" do
    before { send_default_email }

    it "automatically inlines styles" do
      expect(sent_email_content).to include("<body style=")
    end
  end

  describe "Seller stylesheets", :skip_ssrf_stub do
    let(:internal_stylesheet) { "http://10.0.0.5:81/probe.css" }

    before do
      allow(Resolv).to receive(:getaddresses).and_call_original
      allow(Resolv).to receive(:getaddresses).with("cdn.example.com").and_return(["93.184.216.34"])
      stub_request(:get, "https://cdn.example.com/seller.css").to_return(status: 200, body: ".seller-note { color: #0a7d3e; }")
      stub_request(:get, internal_stylesheet).to_return(status: 200, body: ".seller-note { border: 1px solid #c0ffee; }")
      @post.update!(message: %(<p class="seller-note">post body</p><link rel="stylesheet" href="https://cdn.example.com/seller.css"><link rel="stylesheet" href="#{internal_stylesheet}">))
      send_default_email
    end

    it "inlines a public stylesheet but never requests an internal one" do
      note = html_doc(sent_email_content).at_css(".seller-note")
      expect(note["style"]).to include("color: #0a7d3e")
      expect(note["style"]).not_to include("#c0ffee")
      expect(a_request(:get, internal_stylesheet)).not_to have_been_made
    end

    it "still inlines the email's own stylesheet" do
      expect(html_doc(sent_email_content).at_css(".email > .footer")["style"]).to include("max-width: 600px", "text-align: center")
    end
  end

  describe "Seller's design settings" do
    before do
      @post.seller.seller_profile.update!(highlight_color: "#009a49", font: "Roboto Mono", background_color: "#000000")
      send_default_email
    end

    # The footer wordmark is a fixed-colour PNG, so a store theme that puts light text on its
    # background needs the light asset or the mark disappears into the footer.
    it "uses the light footer wordmark on a dark background" do
      expect(html_doc(sent_email_content).at_css("a.wordmark img")["src"]).to include("wordmark_logo_light.png")
    end

    it "keeps the dark footer wordmark on a light background" do
      @post.seller.seller_profile.update!(background_color: "#ffffff")
      send_default_email

      src = html_doc(sent_email_content).at_css("a.wordmark img")["src"]
      expect(src).to include("wordmark_logo.png")
      expect(src).not_to include("wordmark_logo_light.png")
    end

    describe "following the reader's colour scheme" do
      def color_scheme_meta
        html_doc(sent_email_content).at_css('meta[name="color-scheme"]')["content"]
      end

      it "lets a dark-mode reader see a default-theme post dark" do
        @post.seller.seller_profile.update!(background_color: "#ffffff")
        Feature.activate_user(:post_email_reader_color_scheme, @post.seller)
        send_default_email

        expect(color_scheme_meta).to eq("light dark")
        expect(sent_email_content).to include("@media (prefers-color-scheme: dark)")
        # Light text needs its own dark background: the page behind the email can be white.
        expect(sent_email_content).to include("body, .email.post { background-color: #121211 !important; color: #ffffff !important; }")
        expect(html_doc(sent_email_content).at_css("a.wordmark img")["src"]).to include("wordmark_logo_on_white.png")
      end

      it "keeps a default-theme post light only while the feature is off" do
        @post.seller.seller_profile.update!(background_color: "#ffffff")
        send_default_email

        expect(color_scheme_meta).to eq("light only")
        expect(sent_email_content).not_to include("prefers-color-scheme")
      end

      it "keeps a themed post in the seller's colours for every reader" do
        Feature.activate_user(:post_email_reader_color_scheme, @post.seller)
        send_default_email

        expect(color_scheme_meta).to eq("light only")
        expect(sent_email_content).not_to include("prefers-color-scheme")
      end
    end

    it "includes them as CSS" do
      expect(sent_email_content).to include("body {\nbackground-color: #000000; color: #ffffff; font-family: \"Roboto Mono\", \"ABC Favorit\", monospace;\n}")
      # The seller's body rule has to outrank the stylesheet's fallback colour and font.
      expect(html_doc(sent_email_content).at_css("body")["style"]).to include("background-color: #000000", "color: #ffffff", %(font-family: "Roboto Mono"))
    end
  end

  describe "preheader text" do
    before { send_default_email }

    it "is included at the start of the email" do
      expect(body_plaintext(sent_email_content)).to start_with("post body")
    end
  end

  describe "text direction" do
    it "renders the message container with dir=auto so RTL-language content reads right-to-left" do
      send_default_email
      container = html_doc(sent_email_content).at_css("div.rich-text")
      expect(container["dir"]).to eq("auto")
      expect(container["style"]).to include("text-align: start")
    end

    it "marks each top-level text block with dir=auto so mixed-language posts resolve direction per paragraph" do
      @post.update!(message: "<p>English intro</p><p>שלום עולם</p>")
      send_default_email

      paragraphs = html_doc(sent_email_content).css("div.rich-text > p")
      expect(paragraphs.map { |p| p["dir"] }).to eq(%w[auto auto])
    end
  end

  describe "call to action button" do
    before do
      @post.update!(call_to_action_url: "https://cta.example/", call_to_action_text: "Click here")
      send_default_email
    end

    it "is included when CTA url and CTA text are set" do
      node = html_doc(sent_email_content).at_xpath(%(//a[@href="https://cta.example/"]))
      expect(node).to be_present
      expect(node.text).to eq("Click here")
    end
  end

  describe "'View Content' button" do
    it "is not included when there are no attachments" do
      send_default_email
      expect(sent_email_content).not_to include("View content")
    end

    it "is included when there are attachments" do
      @post.product_files << create(:product_file, link: nil, installment: @post)
      url_redirect = create(:url_redirect, installment: @post)
      send_emails(recipients: [{ email: "c1@example.com", url_redirect: }])
      node = html_doc(sent_email_content).at_xpath(%(//a[@href="#{url_redirect.download_page_url}"]))
      expect(node).to be_present
      expect(node.text).to eq("View content")
    end
  end

  describe "Validations" do
    it "raises an error when there are too many recipients" do
      stub_const("#{described_class}::MAX_RECIPIENTS", 2)
      expect do
        send_emails(recipients: [{ email: "c1@example.com" }] * 3)
      end.to raise_error(/too many recipients/i)
    end

    it "raises an error when a recipient has no email" do
      expect do
        send_emails(recipients: [{ email: "" }])
      end.to raise_error(/must have an email/i)
    end

    it "raises an error when a post has files but no url_redirect" do
      @post.product_files << create(:product_file, link: nil, installment: @post)
      expect do
        send_default_email
      end.to raise_error(/must have a url_redirect/i)
    end

    it "raises an error when recipients have inconsistent records" do
      expect do
        send_emails(recipients: [{ email: "c1@example.com", purchase: create(:purchase), follower: create(:follower) }])
      end.to raise_error(/Recipients can't have .* and\/or .* record/i)

      expect do
        send_emails(recipients: [{ email: "c1@example.com", purchase: create(:purchase), affiliate: create(:direct_affiliate) }])
      end.to raise_error(/Recipients can't have .* and\/or .* record/i)

      expect do
        send_emails(recipients: [{ email: "c1@example.com", follower: create(:follower), affiliate: create(:direct_affiliate) }])
      end.to raise_error(/Recipients can't have .* and\/or .* record/i)
    end
  end

  describe "'Reply with a comment' button" do
    it "is not included when allow_comments=false" do
      send_default_email
      expect(sent_email_content).not_to include("Reply with a comment")
    end

    it "is not included when allow_comments=true and shown_on_profile=false" do
      @post.update!(allow_comments: true, shown_on_profile: false)
      send_default_email
      expect(sent_email_content).not_to include("Reply with a comment")
    end

    it "is included when allow_comments=true and shown_on_profile=true" do
      @post.update!(allow_comments: true, shown_on_profile: true)
      send_default_email

      expected_url = view_post_url(
        username: @post.user.username,
        slug: @post.slug,
        host: UrlService.domain_with_protocol
      )

      node = html_doc(sent_email_content).at_xpath(%(//a[@href="#{expected_url}#comments"]))
      expect(node).to be_present
      expect(node.text).to eq("Reply with a comment")
    end
  end

  describe "Update reason" do
    before { @post.update!(installment_type: Installment::SELLER_TYPE) }

    it "names the purchase for a paying recipient" do
      send_emails(recipients: [{ email: "c1@example.com", purchase: create(:purchase, link: create(:product, user: @seller)) }])
      expect(sent_email_content).to include("You've received this email because you've purchased a product from #{@post.seller.name}.")
    end

    it "avoids 'purchased' wording when the recipient's purchase was free" do
      purchase = create(:free_purchase, link: create(:product, user: @seller))
      send_emails(recipients: [{ email: "c1@example.com", purchase: }])
      expect(sent_email_content).to include("You've received this email because you got a product from #{@post.seller.name}.")
    end

    it "names the follow in a follower post" do
      @post.update!(installment_type: Installment::FOLLOWER_TYPE)
      send_emails(recipients: [{ email: "c1@example.com", follower: create(:follower, user: @seller) }])
      expect(sent_email_content).to include("You've received this email because you follow #{@post.seller.name}.")
    end

    it "names the affiliation in an affiliate post" do
      @post.update!(installment_type: Installment::AFFILIATE_TYPE)
      send_emails(recipients: [{ email: "c1@example.com", affiliate: create(:direct_affiliate, seller: @seller) }])
      expect(sent_email_content).to include("You've received this email because you're an affiliate of #{@post.seller.name}.")
    end

    it "names the purchase for a customer in an audience post" do
      @post.update!(installment_type: Installment::AUDIENCE_TYPE)
      send_emails(recipients: [{ email: "c1@example.com", purchase: create(:free_purchase, link: create(:product, user: @seller)) }])
      expect(sent_email_content).to include("You've received this email because you got a product from #{@post.seller.name}.")
    end

    it "claims no purchase for a recipient carrying no purchase, follow or affiliation" do
      send_default_email
      expect(sent_email_content).not_to include("You've received this")
      expect(sent_email_content).not_to include("{{seller_update_reason}}")
    end

    context "when installment_type='product' or 'variant'" do
      before do
        @product = create(:product, user: @seller)
        @post.update!(installment_type: Installment::PRODUCT_TYPE, link: @product)
      end

      it "mentions when it's due to the subscription being cancelled" do
        @product.update!(is_recurring_billing: true)
        @post.update!(workflow_trigger: Installment::MEMBER_CANCELLATION_WORKFLOW_TRIGGER)
        send_emails(recipients: [{ email: "c1@example.com", purchase: create(:purchase, link: @product) }])
        expect(sent_email_content).to include("You've received this email because you cancelled your membership to <a href=\"#{@post.link.long_url}\">#{@post.link.name}</a>.")

        url_redirect = create(:url_redirect, installment: @post)
        send_emails(recipients: [{ email: "c1@example.com", purchase: create(:purchase, link: @product), url_redirect: }])
        expect(sent_email_content).to include("You've received this email because you cancelled your membership to <a href=\"#{url_redirect.download_page_url}\">#{@post.link.name}</a>.")
      end

      it "mentions when it's due to it being an active subscription" do
        @product.update!(is_recurring_billing: true)
        send_emails(recipients: [{ email: "c1@example.com", purchase: create(:purchase, link: @product) }])
        expect(sent_email_content).to include("You've received this email because you subscribed to <a href=\"#{@post.link.long_url}\">#{@post.link.name}</a>.")

        url_redirect = create(:url_redirect, installment: @post)
        send_emails(recipients: [{ email: "c1@example.com", purchase: create(:purchase, link: @product), url_redirect: }])
        expect(sent_email_content).to include("You've received this email because you subscribed to <a href=\"#{url_redirect.download_page_url}\">#{@post.link.name}</a>.")
      end

      it "mentions when it's due to it being a purchase" do
        send_emails(recipients: [{ email: "c1@example.com", purchase: create(:purchase, link: @product) }])
        expect(sent_email_content).to include("You've received this email because you've purchased <a href=\"#{@post.link.long_url}\">#{@post.link.name}</a>.")

        url_redirect = create(:url_redirect, installment: @post)
        send_emails(recipients: [{ email: "c1@example.com", purchase: create(:purchase, link: @product), url_redirect: }])
        expect(sent_email_content).to include("You've received this email because you've purchased <a href=\"#{url_redirect.download_page_url}\">#{@post.link.name}</a>.")
      end

      it "says 'got' instead of 'purchased' when the recipient's purchase was free" do
        purchase = create(:free_purchase, link: @product)
        send_emails(recipients: [{ email: "c1@example.com", purchase: }])
        expect(sent_email_content).to include("You've received this email because you got <a href=\"#{@post.link.long_url}\">#{@post.link.name}</a>.")
      end
    end
  end

  describe "Unsubscribe link" do
    it "links to purchase unsubscribe page when coming with a purchase" do
      allow_any_instance_of(Purchase).to receive(:secure_external_id).and_return("sample-secure-id")
      purchase = create(:purchase, :from_seller, seller: @seller)
      send_emails(recipients: [{ email: "c1@example.com", purchase: }])

      node = html_doc(sent_email_content).at_xpath(%(//a[@href="#{unsubscribe_purchase_url(purchase.secure_external_id(scope: "unsubscribe"))}"]))
      expect(node).to be_present
      expect(node.text).to eq("Unsubscribe")
    end

    it "links to unfollow page when coming with a follower" do
      follower = create(:follower, user: @seller)
      send_emails(recipients: [{ email: "c1@example.com", follower: }])

      node = html_doc(sent_email_content).at_xpath(%(//a[@href="#{cancel_follow_url(follower.external_id)}"]))
      expect(node).to be_present
      expect(node.text).to eq("Unsubscribe")
    end

    it "links to affiliate unsubscribe page when coming with an affiliate" do
      affiliate = create(:direct_affiliate, seller: @seller)
      send_emails(recipients: [{ email: "c1@example.com", affiliate: }])

      node = html_doc(sent_email_content).at_xpath(%(//a[@href="#{unsubscribe_posts_affiliate_url(affiliate.external_id)}"]))
      expect(node).to be_present
      expect(node.text).to eq("Unsubscribe")
    end
  end

  it "sends the correct text / subject / reply-to" do
    @seller.update!(support_email: "custom@example.com")
    send_default_email

    expect(sent_email[:subject]).to include("post title")
    expect(sent_email[:reply_to]).to include("custom@example.com")
    expect(sent_email_content).to include("post title")
    expect(sent_email_content).to include("post body")
  end

  describe "reply-to for a post about one product" do
    before do
      @seller.update!(support_email: "account@example.com")
      product = create(:product, user: @seller, support_email: "product@example.com")
      @post = create(:product_installment, name: "post title", message: "post body", seller: @seller, link: product)
    end

    it "uses the product's support email so replies go to the inbox the seller picked for it" do
      send_default_email

      expect(sent_email[:reply_to]).to include("product@example.com")
    end

    it "falls back to the account address when the product has no support email of its own" do
      @post.link.update!(support_email: nil)
      send_default_email

      expect(sent_email[:reply_to]).to include("account@example.com")
    end

    it "falls back to the account address when the product's support email is blank" do
      # A blank support email is rejected by the model validation, so update_column is the only
      # way to reproduce a row saved before that validation existed. Those rows have to fall
      # back rather than send an empty Reply-To.
      @post.link.update_column(:support_email, "")
      send_default_email

      expect(sent_email[:reply_to]).to include("account@example.com")
    end

    it "uses the product's support email for a post scoped to one of its variants" do
      variant = create(:variant, variant_category: create(:variant_category, link: @post.link))
      @post = create(:variant_installment, name: "post title", message: "post body", seller: @seller, link: @post.link, base_variant: variant)
      send_default_email

      expect(sent_email[:reply_to]).to include("product@example.com")
    end
  end

  it "sets the correct headers" do
    purchase = create(:purchase, :from_seller, seller: @seller)
    follower = create(:follower, user: @seller)
    affiliate = create(:direct_affiliate, seller: @seller)

    send_emails(recipients: [
                  { email: "c1@example.com", purchase: },
                  { email: "c2@example.com", follower: },
                  { email: "c3@example.com", affiliate: },
                ])

    purchase_email = sent_emails["c1@example.com"]
    follower_email = sent_emails["c2@example.com"]
    affiliate_email = sent_emails["c3@example.com"]

    # Purchase email headers
    expect(MailerInfo::Encryption.decrypt(purchase_email[:headers]["X-GUM-Environment"])).to eq(Rails.env)
    expect(MailerInfo::Encryption.decrypt(purchase_email[:headers]["X-GUM-Mailer-Class"])).to eq("CreatorContactingCustomersMailer")
    expect(MailerInfo::Encryption.decrypt(purchase_email[:headers]["X-GUM-Mailer-Method"])).to eq("purchase_installment")
    expect(MailerInfo::Encryption.decrypt(purchase_email[:headers]["X-GUM-Mailer-Args"])).to eq([purchase.id, @post.id].inspect)
    expect(MailerInfo::Encryption.decrypt(purchase_email[:headers]["X-GUM-Category"])).to eq(["CreatorContactingCustomersMailer", "CreatorContactingCustomersMailer.purchase_installment"].to_json)
    expect(MailerInfo::Encryption.decrypt(purchase_email[:headers]["X-GUM-Purchase-Id"])).to eq(purchase.id.to_s)
    expect(MailerInfo::Encryption.decrypt(purchase_email[:headers]["X-GUM-Post-Id"])).to eq(@post.id.to_s)
    expect(purchase_email[:headers]["X-GUM-Email-Provider"]).to eq(MailerInfo::EMAIL_PROVIDER_RESEND)

    # Follower email headers
    expect(MailerInfo::Encryption.decrypt(follower_email[:headers]["X-GUM-Environment"])).to eq(Rails.env)
    expect(MailerInfo::Encryption.decrypt(follower_email[:headers]["X-GUM-Mailer-Class"])).to eq("CreatorContactingCustomersMailer")
    expect(MailerInfo::Encryption.decrypt(follower_email[:headers]["X-GUM-Mailer-Method"])).to eq("follower_installment")
    expect(MailerInfo::Encryption.decrypt(follower_email[:headers]["X-GUM-Mailer-Args"])).to eq([follower.id, @post.id].inspect)
    expect(MailerInfo::Encryption.decrypt(follower_email[:headers]["X-GUM-Category"])).to eq(["CreatorContactingCustomersMailer", "CreatorContactingCustomersMailer.follower_installment"].to_json)
    expect(MailerInfo::Encryption.decrypt(follower_email[:headers]["X-GUM-Follower-Id"])).to eq(follower.id.to_s)
    expect(MailerInfo::Encryption.decrypt(follower_email[:headers]["X-GUM-Post-Id"])).to eq(@post.id.to_s)
    expect(follower_email[:headers]["X-GUM-Email-Provider"]).to eq(MailerInfo::EMAIL_PROVIDER_RESEND)

    # Affiliate email headers
    expect(MailerInfo::Encryption.decrypt(affiliate_email[:headers]["X-GUM-Environment"])).to eq(Rails.env)
    expect(MailerInfo::Encryption.decrypt(affiliate_email[:headers]["X-GUM-Mailer-Class"])).to eq("CreatorContactingCustomersMailer")
    expect(MailerInfo::Encryption.decrypt(affiliate_email[:headers]["X-GUM-Mailer-Method"])).to eq("direct_affiliate_installment")
    expect(MailerInfo::Encryption.decrypt(affiliate_email[:headers]["X-GUM-Mailer-Args"])).to eq([affiliate.id, @post.id].inspect)
    expect(MailerInfo::Encryption.decrypt(affiliate_email[:headers]["X-GUM-Category"])).to eq(["CreatorContactingCustomersMailer", "CreatorContactingCustomersMailer.direct_affiliate_installment"].to_json)
    expect(MailerInfo::Encryption.decrypt(affiliate_email[:headers]["X-GUM-Affiliate-Id"])).to eq(affiliate.id.to_s)
    expect(MailerInfo::Encryption.decrypt(affiliate_email[:headers]["X-GUM-Post-Id"])).to eq(@post.id.to_s)
    expect(affiliate_email[:headers]["X-GUM-Email-Provider"]).to eq(MailerInfo::EMAIL_PROVIDER_RESEND)
  end

  it "creates EmailInfo record" do
    send_emails(recipients: [
                  { email: "c1@example.com", purchase: create(:purchase) },
                  { email: "c2@example.com" },
                ])

    send_emails(recipients: [{ email: "c1@example.com" }])
    expect(EmailInfo.count).to eq(1)
    expect(EmailInfo.first.attributes).to include(
      "type" => "CreatorContactingCustomersEmailInfo",
      "installment_id" => @post.id,
      "email_name" => "purchase_installment",
      "state" => "sent",
      "sent_at" => Time.current,
    )
  end

  it "sends push notifications" do
    purchaser = create(:user, email: "c1@example.com")
    purchase = create(:purchase, purchaser:)
    send_emails(recipients: [{ email: "c1@example.com", purchase: }])

    expect(PushNotificationWorker.jobs.size).to eq(1)
    expect(PushNotificationWorker).to have_enqueued_sidekiq_job(
      purchaser.id,
      Device::APP_TYPES[:consumer],
      @post.subject,
      "By #{@post.seller.name}",
      { "installment_id" => @post.external_id, "purchase_id" => purchase.external_id },
    ).on("low")
  end

  it "runs the provider-delivered callback before post-send side effects" do
    events = []
    allow(@post).to receive(:increment_total_delivered).and_wrap_original do |original_method, *args, **kwargs|
      events << :delivery_statistics
      original_method.call(*args, **kwargs)
    end

    send_emails(recipients: [{ email: "c1@example.com" }], after_provider_delivery: -> { events << :provider_delivery })

    expect(events).to eq([:provider_delivery, :delivery_statistics])
  end

  it "updates delivery statistics" do
    blast_1 = create(:post_email_blast, post: @post, delivery_count: 0)
    send_emails(recipients: [
                  { email: "c1@example.com" },
                  { email: "c2@example.com" }
                ], blast: blast_1)
    Installment.flush_delivered_deltas!

    expect(@post.reload.customer_count).to eq(2)
    expect(blast_1.reload.delivery_count).to eq(2)

    blast_2 = create(:post_email_blast, post: @post, delivery_count: 0)
    send_emails(recipients: [
                  { email: "c3@example.com" }
                ], blast: blast_2)
    Installment.flush_delivered_deltas!

    expect(@post.reload.customer_count).to eq(3)
    expect(blast_2.reload.delivery_count).to eq(1)
  end

  context "when preview email" do
    before do
      create(:user, email: "c1@example.com")
      send_emails(recipients: [{ email: "c1@example.com" }], preview: true)
    end

    it "sends an email" do
      expect(sent_emails.size).to eq(1)
    end

    it "does not record any info" do
      expect(@post.customer_count).to eq(nil)
      expect(EmailInfo.count).to eq(0)
    end

    it "does not send a push notification" do
      expect(PushNotificationWorker.jobs.size).to eq(0)
    end
  end

  describe "Resend API routing" do
    before do
      allow(Rails.application.config.action_mailer).to receive(:perform_deliveries).and_return(true)
      allow(Rails).to receive(:env).and_return(ActiveSupport::StringInquirer.new("production"))
      allow(GlobalConfig).to receive(:get).and_call_original
      allow(GlobalConfig).to receive(:get).with("RESEND_CREATORS_API_KEY").and_return("test_key")
    end

    it "uses Resend::Emails.send for a single recipient" do
      response = double(success?: true)
      expect(Resend::Emails).to receive(:send).with(a_hash_including(to: ["c1@example.com"])).and_return(response)
      expect(Resend::Batch).not_to receive(:send)

      send_emails(recipients: [{ email: "c1@example.com" }])
    end

    it "quotes a seller name containing an RFC 5322 special in the from header" do
      @seller.update!(name: "Smith, John")
      response = double(success?: true)
      expect(Resend::Emails).to receive(:send).with(
        a_hash_including(from: %("Smith, John" <#{@seller.username}@#{CREATOR_CONTACTING_CUSTOMERS_MAIL_DOMAIN}>))
      ).and_return(response)

      send_emails(recipients: [{ email: "c1@example.com" }])
    end

    it "raises ResendApiResponseError when Resend rejects the payload" do
      expect(Resend::Emails).to receive(:send).and_raise(
        Resend::Error::InvalidRequestError.new("The email address length is more than 320 characters long.", 422)
      )

      expect do
        send_emails(recipients: [{ email: "c1@example.com" }])
      end.to raise_error(ResendApiResponseError, "The email address length is more than 320 characters long.")
    end

    it "lets a Resend credentials or routing error through unchanged" do
      error = Resend::Error::InvalidRequestError.new("API key is invalid", 401)
      expect(Resend::Emails).to receive(:send).and_raise(error)

      expect do
        send_emails(recipients: [{ email: "c1@example.com" }])
      end.to raise_error(error)
    end

    it "uses Resend::Batch.send for multiple recipients" do
      response = double(success?: true)
      expect(Resend::Batch).to receive(:send).with(an_instance_of(Array)).and_return(response)
      expect(Resend::Emails).not_to receive(:send)

      send_emails(recipients: [{ email: "c1@example.com" }, { email: "c2@example.com" }])
    end
  end

  it "includes a link to Gumroad" do
    send_default_email
    node = html_doc(sent_email_content).at_xpath(%(//div[contains(@class, 'footer')]/a[@href="#{root_url}"]))
    expect(node).to be_present
    expect(node.text).to include("Powered by")
  end

  describe "Cache" do
    it "prevents the template from being rendered several times for the same post, across multiple calls" do
      cache = {}
      expect(ApplicationController.renderer).to receive(:render).twice.and_call_original
      send_emails(recipients: [
                    { email: "c1@example.com" },
                    { email: "c2@example.com" }
                  ], cache:)
      send_emails(recipients: [
                    { email: "c3@example.com" },
                    { email: "c4@example.com" }
                  ], cache:)
      send_emails(
        post: create(:post),
        recipients: [
          { email: "c1@example.com" },
          { email: "c2@example.com" }
        ], cache:)
    end
  end

  describe "follower recipients at the provider handoff" do
    # Takes the provider branch and captures the payload where it enters the Resend SDK.
    def capture_provider_requests
      requests = []
      [Resend::Batch, Resend::Emails].each do |sdk|
        allow(sdk).to receive(:send) do |payload|
          requests << Array.wrap(payload)
          double(success?: true, body: "")
        end
      end
      allow(Rails.env).to receive(:test?).and_return(false)
      requests
    end

    def requested_addresses(request) = request.flat_map { _1[:to] }

    it "hands over only the follows still live at the seller and address, and every buyer and affiliate" do
      following = create(:active_follower, user: @seller, email: "following@example.com")
      unfollowed = create(:active_follower, user: @seller, email: "unfollowed@example.com")
      unconfirmed = create(:follower, user: @seller, email: "unconfirmed@example.com")
      moved = create(:active_follower, user: @seller, email: "moved@example.com")
      elsewhere = create(:active_follower, email: "elsewhere@example.com")
      removed = create(:active_follower, user: @seller, email: "removed@example.com")
      purchase = create(:purchase, email: "buyer@example.com")
      affiliate = create(:direct_affiliate, seller: @seller)
      blast = create(:post_email_blast, post: @post, delivery_count: 0)
      recipients = [
        { email: following.email, follower: Follower.new(id: following.id) },
        { email: unfollowed.email, follower: Follower.new(id: unfollowed.id) },
        { email: unconfirmed.email, follower: unconfirmed },
        { email: "moved@example.com", follower: moved },
        { email: elsewhere.email, follower: elsewhere },
        { email: removed.email, follower: Follower.new(id: removed.id) },
        { email: purchase.email, purchase: },
        { email: "affiliate@example.com", affiliate: },
      ]
      unfollowed.mark_deleted!
      moved.update!(email: "moved-on@example.com")
      Follower.where(id: removed.id).delete_all
      requests = capture_provider_requests

      send_emails(recipients:, blast:)
      Installment.flush_delivered_deltas!

      expect(requests.size).to eq(1)
      expect(requested_addresses(requests.first)).to eq(["following@example.com", "buyer@example.com", "affiliate@example.com"])
      expect(blast.reload.delivery_count).to eq(3)
      expect(@post.reload.customer_count).to eq(3)
    end

    it "calls the provider for nobody when every recipient's follow has ended" do
      unfollowed = create(:active_follower, user: @seller, email: "unfollowed@example.com")
      unfollowed.mark_deleted!
      requests = capture_provider_requests

      send_emails(recipients: [{ email: unfollowed.email, follower: Follower.new(id: unfollowed.id) }])

      expect(requests).to be_empty
    end
  end
end
