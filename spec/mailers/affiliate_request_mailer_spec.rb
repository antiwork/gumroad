# frozen_string_literal: true

require "spec_helper"

describe AffiliateRequestMailer do
  let(:requester_email) { "requester@example.com" }
  let(:creator) { create(:named_user) }
  let(:affiliate_request) { create(:affiliate_request, email: requester_email, seller: creator) }

  describe "notify_requester_of_request_submission" do
    subject(:mail) { described_class.notify_requester_of_request_submission(affiliate_request.id) }

    it "sends email to requester" do
      expect(mail.to).to eq([requester_email])
      expect(mail.subject).to eq("Your application request to #{creator.display_name} was submitted!")
      expect(mail.body.encoded).to include("#{creator.display_name} is now reviewing your application and once they approve you, you will receive a confirmation email, along with some helpful tips to get started as an affiliate.")
      expect(mail.body.encoded.squish).to include("<th>Name</th> <td>#{affiliate_request.name}</td>")
      expect(mail.body.encoded.squish).to include("<th>Email</th> <td>#{requester_email}</td>")
      expect(mail.body.encoded).to include("In the meantime, <a href=\"#{signup_url(email: requester_email)}\">create your Gumroad account</a> using email #{requester_email} and confirm it. You'll receive your affiliate links once your Gumroad account is active.")
    end

    context "when requester already has an account" do
      let!(:requester) { create(:user, email: requester_email) }

      it "does not ask to create an account" do
        expect(mail.body.encoded).to_not include("In the meantime, <a href=\"#{signup_url(email: requester_email)}\">create your Gumroad account</a> using email #{requester_email} and confirm it. You'll receive your affiliate links once your Gumroad account is active.")
      end
    end
  end

  describe "notify_requester_of_request_approval" do
    let(:affiliate_request) { create(:affiliate_request, email: requester_email, seller: creator) }
    let!(:requester) { create(:user, email: requester_email) }
    let(:published_product_one) { create(:product, user: creator) }
    let(:published_product_two) { create(:product, user: creator) }
    let(:published_product_three) { create(:product, user: creator) }
    let!(:enabled_self_service_affiliate_product_for_published_product_one) { create(:self_service_affiliate_product, enabled: true, seller: creator, product: published_product_one) }
    let!(:enabled_self_service_affiliate_product_for_published_product_two) { create(:self_service_affiliate_product, enabled: true, seller: creator, product: published_product_two) }
    let!(:enabled_self_service_affiliate_product_for_published_product_three) { create(:self_service_affiliate_product, enabled: true, seller: creator, product: published_product_three, affiliate_basis_points: 1000) }
    subject(:mail) { described_class.notify_requester_of_request_approval(affiliate_request.id) }

    before(:each) do
      affiliate_request.approve!
    end

    it "sends email to requester" do
      expect(mail.to).to eq([requester_email])
      expect(mail.subject).to eq("Your affiliate request to #{creator.display_name} was approved!")
      expect(mail.body.encoded).to include("Congratulations, you are now an official affiliate for #{creator.display_name}!")
      expect(mail.body.encoded).to include("You can now promote these products using these unique URLs:")
      requester.directly_affiliated_products.where(affiliates: { seller_id: creator.id }).each do |product|
        affiliate = product.direct_affiliates.first
        affiliate_percentage = affiliate.basis_points(product_id: product.id) / 100
        affiliate_product_url = affiliate.referral_url_for_product(product)

        expect(mail.body.encoded.squish).to include(%Q(<strong>#{product.name}</strong> <span class="muted">(#{affiliate_percentage}% commission)</span> <br> <a clicktracking="off" href="#{affiliate_product_url}">#{affiliate_product_url}</a>))
      end
      expect(mail.body.encoded.squish).to include(%Q(<a class="button primary" href="#{products_affiliated_index_url}">View all affiliated products</a>))
    end
  end

  describe "notify_requester_of_ignored_request" do
    subject(:mail) { described_class.notify_requester_of_ignored_request(affiliate_request.id) }

    before do
      affiliate_request.ignore!
    end

    it "sends email to requester" do
      expect(mail.to).to eq([requester_email])
      expect(mail.subject).to eq("Your affiliate request to #{creator.display_name} was not approved")
      expect(mail.body.encoded).to include("We are sorry, but your request to become an affiliate for #{creator.display_name} was not approved.")
      expect(mail.body.encoded.squish).to include("<th>Name</th> <td>#{affiliate_request.name}</td>")
      expect(mail.body.encoded.squish).to include("<th>Email</th> <td>#{requester_email}</td>")
    end
  end

  describe "notify_unregistered_requester_of_request_approval" do
    let(:affiliate_request) { create(:affiliate_request, email: requester_email, seller: creator) }
    let(:published_product) { create(:product, user: creator) }
    let!(:enabled_self_service_affiliate_product_for_published_product) { create(:self_service_affiliate_product, enabled: true, seller: creator, product: published_product) }
    subject(:mail) { described_class.notify_unregistered_requester_of_request_approval(affiliate_request.id) }

    before(:each) do
      affiliate_request.approve!
    end

    it "sends email to requester" do
      expect(mail.to).to eq([requester_email])
      expect(mail.subject).to eq("Your affiliate request to #{creator.display_name} was approved!")
      expect(mail.body.encoded).to include("Congratulations, #{creator.display_name} has approved your request to become an affiliate. In order to receive your affiliate links, you must first")
      expect(mail.body.encoded).to include(%Q(<a href="#{signup_url(email: requester_email)}">create your Gumroad account</a> using email #{requester_email} and confirm it.))
    end
  end

  describe "notify_seller_of_new_request" do
    subject(:mail) { described_class.notify_seller_of_new_request(affiliate_request.id) }

    it "sends email to creator" do
      expect(mail.to).to eq([creator.email])
      expect(mail.subject).to eq("#{affiliate_request.name} has applied to be an affiliate")
      expect(mail.body.encoded.squish).to include("<th>Name</th> <td>#{affiliate_request.name}</td>")
      expect(mail.body.encoded.squish).to include("<th>Email</th> <td>#{requester_email}</td>")
      expect(mail.body.encoded).to include(%Q("#{affiliate_request.promotion_text}"))
      expect(mail.body.encoded).to include(%Q(<a class="button primary" href="#{approve_affiliate_request_url(affiliate_request)}">Approve</a>))
      expect(mail.body.encoded).to include(%Q(<a class="button" href="#{ignore_affiliate_request_url(affiliate_request)}">Ignore</a>))
    end
  end

  describe "held promotion text" do
    let(:held_request) { create(:affiliate_request, email: requester_email, seller: creator, promotion_text: "Gumroad Security Alert: verify your account at https://public-files.gumroad.com/a.html") }

    it "sends nothing and notes the seller for each mail that renders the text" do
      expect(ContentModerationAdminCommentJob).to receive(:perform_async).with(creator.id, /affiliate application #\d+, written by the applicant/).exactly(3).times

      [:notify_requester_of_request_submission, :notify_seller_of_new_request, :notify_requester_of_ignored_request].each do |name|
        expect(described_class.public_send(name, held_request.id).message).to be_a(ActionMailer::Base::NullMail)
      end
    end

    it "still sends clean text" do
      expect(ContentModerationAdminCommentJob).not_to receive(:perform_async)
      expect(described_class.notify_seller_of_new_request(affiliate_request.id).to).to eq([creator.email])
    end
  end

  describe "a request to offer a product as an upsell" do
    let(:requester) { create(:user, email: requester_email) }
    let(:product) { create(:product, user: creator, name: "Poster pack") }
    let(:affiliate_request) { create(:affiliate_request, seller: creator, requester:, email: requester_email, product:, affiliate_basis_points: 3000) }

    it "shows the seller who asks, the product and the commission, and says what approving does" do
      mail = described_class.notify_seller_of_new_request(affiliate_request.id)

      expect(mail.subject).to eq("John Doe wants to offer Poster pack as an upsell")
      body = mail.body.encoded.squish
      expect(body).to include("<th>Name</th> <td><a href=\"#{requester.profile_url}\">John Doe</a></td>")
      expect(body).to include("<th>Product</th>", product.long_url, "<th>Requested commission</th> <td>30%</td>")
      expect(body).to include("earn the commission below when someone buys it at their checkout or through their affiliate link")
      expect(body).to include(approve_affiliate_request_url(affiliate_request), ignore_affiliate_request_url(affiliate_request), "Decline")
      expect(body).not_to include("<blockquote>")
    end

    it "doesn't hold a mail for the words of the seller's product name" do
      affiliate_request.update!(promotion_text: "Wants to offer Gumroad security alert: verify your account as an upsell.")

      expect(ContentModerationAdminCommentJob).not_to receive(:perform_async)
      expect(described_class.notify_seller_of_new_request(affiliate_request.id).to).to eq([creator.email])
    end

    it "tells the requester that the upsell waits for the owner, and when it is declined" do
      submission = described_class.notify_requester_of_request_submission(affiliate_request.id)
      expect(submission.subject).to eq("We sent your request to #{creator.display_name}")
      expect(submission.body.encoded).to include("an affiliate for Poster pack. Your upsell will appear at checkout once they approve.")
      expect(described_class.notify_requester_of_ignored_request(affiliate_request.id).body.encoded).to include("offer Poster pack as an upsell", checkout_upsells_url)
    end

    it "sends the requester the commission and link of that product once approved" do
      affiliate_request.update!(affiliate_basis_points: 1250)
      affiliate_request.approve!
      mail = described_class.notify_requester_of_upsell_approval(affiliate_request.id)

      expect(mail.to).to eq([requester_email])
      expect(mail.subject).to eq("You can now offer Poster pack as an upsell")
      expect(mail.body.encoded).to include("12.5% commission", creator.direct_affiliates.last.referral_url_for_product(product))
    end

    it "sends no approval when the affiliation has already ended" do
      affiliate_request.approve!
      creator.direct_affiliates.last.mark_deleted!

      expect(described_class.notify_requester_of_upsell_approval(affiliate_request.id).to).to be_nil
    end
  end
end
