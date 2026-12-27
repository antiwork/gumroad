# frozen_string_literal: true

require "spec_helper"

describe LibraryTransferMailer do
  let(:sender) { create(:user, name: "Buy pills at spam.example") }
  let(:recipient) { create(:user) }
  let(:purchase) { create(:purchase, purchaser: sender, email: sender.email, link: create(:product, name: "Art <b>Pack</b>")) }

  def offer(purchase: nil)
    LibraryTransfer.create!(sender:, to_email: "new@example.com", purchase:)
  end

  describe "#invite" do
    it "links to the offer without any text the sender or a seller wrote" do
      transfer = offer(purchase:)
      mail = described_class.invite(transfer.token)

      expect(mail.to).to eq(["new@example.com"])
      expect(mail.subject).to eq("Someone wants to transfer a product to you on Gumroad")
      expect(mail.body.encoded).to include(sender.email, "/library/transfers/#{transfer.token}")
      expect(mail.body.encoded).not_to include("Buy pills")
      expect(mail.body.encoded).not_to include("Pack")
    end

    it "sends nothing once the offer is cancelled" do
      transfer = offer
      LibraryTransfer.cancel_pending_for(sender)

      expect { described_class.invite(transfer.token).deliver_now }.not_to change(ActionMailer::Base.deliveries, :count)
    end
  end

  it "tells the sender what is waiting" do
    mail = described_class.requested(offer(purchase:).token)

    expect(mail.to).to eq([sender.email])
    expect(mail.body.encoded).to include("Art &lt;b&gt;Pack&lt;/b&gt; to new@example.com")
  end

  it "tells the sender when everything moved" do
    mail = described_class.completed_for_sender(sender.id, "new@example.com", nil, [], false)

    expect(mail.subject).to eq("Your transfer is complete")
    expect(mail.body.encoded).to include("Your products are now in their Library and no longer in yours.")
  end

  it "tells the sender what moved and what stayed" do
    mail = described_class.completed_for_sender(sender.id, "new@example.com", nil, ["<i>Stayed</i>"], true)

    expect(mail.subject).to eq("Some of your products weren't transferred")
    expect(mail.body.encoded).to include("Some of your products are now in their Library", "We won't charge your card", "&lt;i&gt;Stayed&lt;/i&gt;")
  end

  it "tells the sender when nothing moved" do
    mail = described_class.not_completed(sender.id, "new@example.com", ["Stayed"])

    expect(mail.to).to eq([sender.email])
    expect(mail.body.encoded).to include("still in your Library", "Stayed")
  end

  it "tells the recipient what arrived and how a membership renews" do
    mail = described_class.completed_for_recipient(recipient.id, sender.email, "Art Pack", true)

    expect(mail.to).to eq([recipient.email])
    expect(mail.subject).to eq("Your product is in your Library")
    expect(mail.body.encoded).to include("Art Pack from #{sender.email} is now in your Library", "Memberships renew on the card", "Without a saved card, a membership ends")
  end
end
