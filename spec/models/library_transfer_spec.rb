# frozen_string_literal: true

require "spec_helper"

describe LibraryTransfer do
  let(:sender) { create(:user) }
  let(:purchase) { create(:purchase, purchaser: sender, email: sender.email) }

  def create_transfer(**attributes)
    described_class.create!(sender:, to_email: "new@example.com", **attributes)
  end

  it "stores an offer that expires" do
    transfer = create_transfer(purchase:)

    found = described_class.find(transfer.token)
    expect(found).to have_attributes(sender:, to_email: "new@example.com", purchase_id: purchase.id, everything?: false, product_name: purchase.link.name)
    expect(found.purchases).to eq([purchase])
    expect($redis.ttl(RedisKey.library_transfer(transfer.token))).to be_within(5).of(7.days.to_i)
  end

  it "replaces the sender's previous offer" do
    first = create_transfer(purchase:)
    second = create_transfer

    expect(described_class.find(first.token)).to be_nil
    expect(described_class.pending_for(sender)).to have_attributes(token: second.token, everything?: true, product_name: nil)
  end

  it "ignores an offer the sender can no longer see" do
    transfer = create_transfer
    $redis.set(RedisKey.library_transfer_pending(sender.id), "another-token")

    expect(described_class.find(transfer.token)).to be_nil
  end

  it "finds nothing for tokens that aren't offers" do
    create_transfer
    described_class.reserve_daily_send(sender)

    [nil, "", "nope", { "a" => "b" }, "pending:#{sender.id}", "daily_count:#{sender.id}:#{Date.current.iso8601}"].each do |token|
      expect(described_class.find(token)).to be_nil
    end
  end

  it "can be claimed only once" do
    transfer = create_transfer

    expect(transfer.claim!).to be(true)
    expect(transfer.claim!).to be(false)
    expect(described_class.pending_for(sender)).to be_nil
  end

  describe "#restore!" do
    it "makes a claimed offer work again until its first expiry date" do
      transfer = travel_to(2.days.ago) { create_transfer(purchase:) }
      transfer.claim!

      transfer.restore!

      expect(described_class.pending_for(sender)).to have_attributes(token: transfer.token, to_email: "new@example.com", purchase_id: purchase.id)
      expect($redis.ttl(RedisKey.library_transfer(transfer.token))).to be_within(5).of(5.days.to_i)
    end

    it "doesn't bring back an offer the sender cancelled while it was being accepted" do
      transfer = create_transfer
      transfer.claim!
      described_class.cancel_pending_for(sender)

      transfer.restore!

      expect(described_class.find(transfer.token)).to be_nil
    end

    it "doesn't replace an offer the sender sent while it was being accepted" do
      transfer = create_transfer
      transfer.claim!
      newer = create_transfer(purchase:)

      transfer.restore!

      expect(described_class.find(transfer.token)).to be_nil
      expect(described_class.pending_for(sender)).to have_attributes(token: newer.token)
    end
  end

  it "limits sends per day" do
    results = Array.new(described_class::DAILY_LIMIT + 1) { described_class.reserve_daily_send(sender) }

    expect(results.tally).to eq(true => described_class::DAILY_LIMIT, false => 1)
  end

  describe "#complete!" do
    let(:recipient) { create(:user, email: "new@example.com") }

    it "emails both people when something moved" do
      transfer = create_transfer(purchase:)

      expect { transfer.complete!(recipient) }
        .to have_enqueued_mail(LibraryTransferMailer, :completed_for_sender).with(sender.id, recipient.email, purchase.link.name, [], false)
        .and have_enqueued_mail(LibraryTransferMailer, :completed_for_recipient).with(recipient.id, sender.email, purchase.link.name, false)
    end

    it "tells the sender when nothing in the Library could move" do
      purchase.update!(is_reassignment_locked: true)

      expect { create_transfer.complete!(recipient) }
        .to have_enqueued_mail(LibraryTransferMailer, :not_completed).with(sender.id, recipient.email, [purchase.link.name])
    end
  end
end
