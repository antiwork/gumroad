# frozen_string_literal: true

require "spec_helper"

describe OneOffMailer do
  let(:email) { "seller@example.com" }
  let(:reply_to) { ApplicationMailer::NOREPLY_EMAIL_WITH_NAME }

  describe "#email" do
    let(:subject) { "Email subject" }
    let(:body) { "Email body" }

    it "adds one-click unsubscribe headers and a footer link when given an unsubscribe URL" do
      mail = described_class.email(email:, subject:, body:, unsubscribe_url: "https://example.com/unsubscribe/abc")

      expect(mail["List-Unsubscribe"].value).to eq("<https://example.com/unsubscribe/abc>")
      expect(mail["List-Unsubscribe-Post"].value).to eq("List-Unsubscribe=One-Click")
      expect(mail.body.encoded).to include("https://example.com/unsubscribe/abc")
    end

    it "shows the image above the body, with its URL and alt text escaped" do
      mail = described_class.email(email:, subject:, body:, image_url: "https://public-files.gumroad.com/a?b=1&c=2", image_alt: %(Fees "drop"))
      html = Nokogiri::HTML(mail.body.decoded)
      image = html.at_css(".main img")

      expect(image["src"]).to eq("https://public-files.gumroad.com/a?b=1&c=2")
      expect(image["alt"]).to eq(%(Fees "drop"))
      expect(html.at_css(".main").to_html.index("<img")).to be < html.at_css(".main").to_html.index(body)
    end

    it "shows no image by default" do
      mail = described_class.email(email:, subject:, body:)

      expect(Nokogiri::HTML(mail.body.decoded).at_css(".main img")).to be_nil
    end

    it "starts with the first words of the body, which the inbox shows next to the subject" do
      mail = described_class.email(email:, subject:, body: "<p>Hi there,</p><p>Fees &amp; limits changed.</p>")

      expect(Nokogiri::HTML(mail.body.decoded).at_css("body").text.squish).to start_with("Hi there, Fees & limits changed.")
    end

    it "adds no unsubscribe headers by default" do
      mail = described_class.email(email:, subject:, body:)

      expect(mail["List-Unsubscribe"]).to be_nil
    end

    it "doesn't send attempt to email if both email and id are not provided" do
      mail = described_class.email(subject:, body:)
      expect(mail.message).to be_a(ActionMailer::Base::NullMail)
    end

    it "doesn't send email if user has been marked as deleted" do
      deleted_user = create(:user, :deleted)
      mail = described_class.email(user_id: deleted_user.id, subject:, body:)
      expect(mail.message).to be_a(ActionMailer::Base::NullMail)
    end

    it "doesn't send email if user is suspended" do
      suspended_user = create(:tos_user)
      mail = described_class.email(user_id: suspended_user.id, subject:, body:)
      expect(mail.message).to be_a(ActionMailer::Base::NullMail)
    end

    it "doesn't send email if email address provided is invalid" do
      mail = described_class.email(email: "notvalid", subject:, body:)
      expect(mail.message).to be_a(ActionMailer::Base::NullMail)
    end

    it "sets correct attributes" do
      mail = described_class.email(email:, subject:, body:)
      expect(mail.from).to include("hi@#{CUSTOMERS_MAIL_DOMAIN}")
      expect(mail.subject).to eq(subject)
      expect(mail.body.encoded).to include(body)
      expect(mail.reply_to).to be(nil)
    end

    it "allows safe html tags and strips unsafe ones" do
      mail = described_class.email(email:, subject:, body: "<a href=\"http://example.com\">link</a><script>alert('hello')</script>")
      expect(mail.body.encoded).to include("<a href=\"http://example.com\">link</a>")
      expect(mail.body.encoded).not_to include("<script>")
    end

    it "sets reply_to header if provided" do
      mail = described_class.email(email:, subject:, body:, reply_to:)
      expect(mail.reply_to).to include(ApplicationMailer::NOREPLY_EMAIL)

      mail = described_class.email(email:, subject:, body:)
      expect(mail.reply_to).to be(nil)
    end

    it "uses default from email when from parameter is not provided" do
      mail = described_class.email(email:, subject:, body:)
      expect(mail.from).to eq(["hi@#{CUSTOMERS_MAIL_DOMAIN}"])
    end

    it "uses custom from email when from parameter is provided" do
      custom_from = "Custom Name <custom@#{CREATOR_CONTACTING_CUSTOMERS_MAIL_DOMAIN}>"
      mail = described_class.email(email:, subject:, body:, from: custom_from, sender_domain: "creators")
      expect(mail.from).to eq(["custom@#{CREATOR_CONTACTING_CUSTOMERS_MAIL_DOMAIN}"])
    end

    it "uses default sender_domain (customers) when sender_domain parameter is not provided" do
      expect(MailerInfo).to receive(:random_delivery_method_options).with(domain: :customers, to: email).and_call_original
      described_class.email(email:, subject:, body:).deliver_now
    end

    it "uses custom sender_domain when sender_domain parameter is provided" do
      expect(MailerInfo).to receive(:random_delivery_method_options).with(domain: :creators, to: email).and_call_original
      custom_from = "Custom Name <custom@#{CREATOR_CONTACTING_CUSTOMERS_MAIL_DOMAIN}>"
      described_class.email(email:, subject:, body:, from: custom_from, sender_domain: "creators").deliver_now
    end
  end

  describe "#email_using_installment" do
    let(:installment) { create(:installment, name: "My first installment", allow_comments: false) }
    let(:installment_external_id) { installment.external_id }

    it "doesn't send the email if neither recipient user ID nor recipient email is provided" do
      mail = described_class.email_using_installment(subject:, installment_external_id:)
      expect(mail.message).to be_a(ActionMailer::Base::NullMail)
    end

    it "doesn't send the email if the recipient user has been marked as deleted" do
      deleted_user = create(:user, :deleted)
      mail = described_class.email_using_installment(user_id: deleted_user.id, installment_external_id:)
      expect(mail.message).to be_a(ActionMailer::Base::NullMail)
    end

    it "doesn't send the email if the recipient user is suspended" do
      suspended_user = create(:tos_user)
      mail = described_class.email_using_installment(user_id: suspended_user.id, installment_external_id:)
      expect(mail.message).to be_a(ActionMailer::Base::NullMail)
    end

    it "doesn't send the email if the provided recipient email address is invalid" do
      mail = described_class.email_using_installment(email: "notvalid", installment_external_id:)
      expect(mail.message).to be_a(ActionMailer::Base::NullMail)
    end

    it "uses the provided installment's name to set the subject" do
      mail = described_class.email_using_installment(email:, installment_external_id:)
      expect(mail.subject).to eq("My first installment")
    end

    it "allows overriding the subject" do
      subject = "Another subject"
      mail = described_class.email_using_installment(email:, installment_external_id:, subject:)
      expect(mail.subject).to eq(subject)
    end

    it "generates the email body from the installment" do
      mail = described_class.email_using_installment(email:, installment_external_id:)
      expect(mail.body.encoded).to include(installment.message)
    end

    it "renders the message container with dir=auto so RTL-language content reads right-to-left" do
      mail = described_class.email_using_installment(email:, installment_external_id:)
      expect(mail.body.encoded).to include('<div class="rich-text" dir="auto">')
    end

    it "marks each top-level text block with dir=auto so mixed-language messages resolve direction per paragraph" do
      installment.update!(message: "<p>English intro</p><p>שלום עולם</p>")
      mail = described_class.email_using_installment(email:, installment_external_id:)

      paragraphs = Nokogiri::HTML(mail.body.encoded).css("div.rich-text > p")
      expect(paragraphs.map { |p| p["dir"] }).to eq(%w[auto auto])
    end

    it "sets reply_to header if provided" do
      mail = described_class.email_using_installment(email:, subject:, installment_external_id:, reply_to:)
      expect(mail.reply_to).to include(ApplicationMailer::NOREPLY_EMAIL)

      mail = described_class.email(email:, subject:, body:)
      expect(mail.reply_to).to be(nil)
    end

    it "does not show the unsubscribe link" do
      mail = described_class.email_using_installment(email:, installment_external_id:)
      expect(mail.body.encoded).not_to include("Unsubscribe")
    end
  end
end
