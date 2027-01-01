# frozen_string_literal: true

require "spec_helper"

describe GdprGiftAnonymizer do
  let(:product) { create(:product) }
  let(:gift) { create(:gift, link: product, gifter_email: "giver@example.com", giftee_email: "recipient@example.com", gift_note: "Happy birthday") }
  let(:checkout) { { link: product, full_name: "Gina Giver", zip_code: "10001", state: "NY", country: "United States", ip_address: "10.0.0.1", ip_country: "Canada", browser_guid: "giver-cookie" } }
  let(:mailing_address) { { full_name: "Rita Recipient", street_address: "1 Main St", city: "San Francisco", state: "CA", zip_code: "94107", country: "United States" } }
  let!(:giver_purchase) { create(:purchase, :gift_sender, **checkout, gift_given: gift, email: "giver@example.com") }
  let!(:recipient_purchase) { create(:purchase, :gift_receiver, **checkout, gift_received: gift, email: "recipient@example.com") }

  def erase(email, *purchases)
    described_class.new(
      email:,
      anonymized_email: "erased@deleted.gumroad.com",
      purchase_ids: purchases.map(&:id),
      purchase_pii: { email: "erased@deleted.gumroad.com", full_name: "[deleted]", street_address: nil, city: nil, state: nil, zip_code: nil, country: nil, ip_address: nil, ip_country: nil, browser_guid: nil }
    ).anonymize!
  end

  context "when the giver is erased" do
    it "clears their side of the gift, the note and the copy of their checkout" do
      counts = erase("giver@example.com", giver_purchase)

      expect(gift.reload).to have_attributes(gifter_email: "erased@deleted.gumroad.com", giftee_email: "recipient@example.com", gift_note: nil)
      expect(recipient_purchase.reload).to have_attributes(email: "recipient@example.com", full_name: nil, state: nil, zip_code: nil, country: nil, ip_address: nil, ip_country: nil, browser_guid: nil)
      expect(counts).to include(gifts_as_gifter: 1, gifts_as_giftee: 0, gift_purchases: 1)
    end

    it "keeps the recipient's own address on a mailed gift" do
      Purchase.where(id: [giver_purchase, recipient_purchase]).update_all(mailing_address)

      erase("giver@example.com", giver_purchase)

      expect(recipient_purchase.reload).to have_attributes(**mailing_address, ip_address: nil, ip_country: nil, browser_guid: nil)
    end

    it "redacts the answers given at checkout and keeps the recipient's later ones" do
      checkout_answer = create(:purchase_custom_field, purchase: recipient_purchase, value: "Gina's answer")
      later_answer = create(:purchase_custom_field, purchase: recipient_purchase, value: "Rita's answer", is_post_purchase: true)

      erase("giver@example.com", giver_purchase)

      expect(checkout_answer.reload.value).to eq("[redacted]")
      expect(later_answer.reload.value).to eq("Rita's answer")
    end

    it "redacts the copy in the version history of the recipient's purchase", :versioning do
      recipient_purchase.update!(full_name: "Gina G.")

      counts = erase("giver@example.com", giver_purchase)

      history = recipient_purchase.versions.reload.flat_map { [_1.object, _1.object_changes] }.join
      expect(history).not_to match(/Gina|10\.0\.0\.1|giver-cookie/)
      expect(history).to include("recipient@example.com")
      expect(counts[:versions]).to eq(2)
    end

    it "updates the recipient's purchase in the search index" do
      ElasticsearchIndexerWorker.clear

      erase("giver@example.com", giver_purchase)

      expect(ElasticsearchIndexerWorker).to have_enqueued_sidekiq_job(
        "update",
        { "record_id" => recipient_purchase.id, "class_name" => "Purchase", "fields" => %w[full_name country_or_ip_country ip_country] }
      )
    end
  end

  context "when the recipient is erased" do
    it "clears their side of the gift and leaves the giver's checkout alone" do
      counts = erase("recipient@example.com", recipient_purchase)

      expect(gift.reload).to have_attributes(gifter_email: "giver@example.com", giftee_email: "erased@deleted.gumroad.com", gift_note: nil)
      expect(giver_purchase.reload).to have_attributes(checkout.except(:link))
      expect(counts).to include(gifts_as_gifter: 0, gifts_as_giftee: 1, gift_purchases: 0)
    end

    it "clears the name and address a gift was mailed to, except what the tax reports need" do
      Purchase.where(id: [giver_purchase, recipient_purchase]).update_all(mailing_address)

      erase("recipient@example.com", recipient_purchase)

      expect(giver_purchase.reload).to have_attributes(
        full_name: nil, street_address: nil, city: nil, state: "CA", zip_code: "94107", country: "United States",
        email: "giver@example.com", ip_address: "10.0.0.1", browser_guid: "giver-cookie"
      )
    end
  end

  it "finds a gift by the person's purchase when the gift has another address of theirs" do
    gift.update_columns(gifter_email: "old@example.com")

    erase("giver@example.com", giver_purchase)

    expect(gift.reload).to have_attributes(gifter_email: "erased@deleted.gumroad.com", gift_note: nil)
  end

  it "finds a gift by address when the purchase is not among the person's own" do
    erase("GIVER@example.com")

    expect(gift.reload).to have_attributes(gifter_email: "erased@deleted.gumroad.com", gift_note: nil)
  end

  it "clears what an earlier erasure left behind" do
    gift.update_columns(gifter_email: "erased@deleted.gumroad.com")

    erase(nil)

    expect(gift.reload.gift_note).to be_nil
    expect(recipient_purchase.reload.browser_guid).to be_nil
  end

  it "leaves both purchases of a gift to oneself to the erasure of the person's own purchases" do
    gift.update_columns(giftee_email: "giver@example.com")

    erase("giver@example.com", giver_purchase, recipient_purchase)

    expect(gift.reload).to have_attributes(gifter_email: "erased@deleted.gumroad.com", giftee_email: "erased@deleted.gumroad.com", gift_note: nil)
    expect([giver_purchase, recipient_purchase].map { _1.reload.browser_guid }).to eq(%w[giver-cookie giver-cookie])
  end

  it "leaves other people's gifts alone" do
    erase("someone@example.com", create(:purchase, email: "someone@example.com"))

    expect(gift.reload).to have_attributes(gifter_email: "giver@example.com", giftee_email: "recipient@example.com", gift_note: "Happy birthday")
    expect(recipient_purchase.reload).to have_attributes(checkout.except(:link))
  end
end
