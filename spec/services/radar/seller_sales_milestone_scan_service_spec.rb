# frozen_string_literal: true

require "spec_helper"

describe Radar::SellerSalesMilestoneScanService do
  before { stub_const("Radar::SellerSalesMilestoneScanService::MILESTONES", [3, 5, 8]) }

  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }

  def sell(count, at: Time.current)
    count.times { create(:purchase, link: product, created_at: at) }
  end

  def review(type: Comment::COMMENT_TYPE_COMPLIANT, at: Time.current)
    create(:comment, commentable: seller, comment_type: type, created_at: at)
  end

  def due
    described_class.call[:sellers]
  end

  it "reports a seller who just crossed a milestone and was never reviewed" do
    sell(3)

    expect(due.map { |s| s[:seller_id] }).to eq([seller.id])
    expect(due.first).to include(milestone: 3, lifetime_sales: 3, recent_sales: 3, last_reviewed_at: nil, email: seller.email)
  end

  it "skips a seller below the first milestone" do
    sell(2)

    expect(due).to be_empty
  end

  it "reports only the highest milestone crossed" do
    sell(5)

    expect(due.first).to include(milestone: 5)
  end

  it "skips a seller whose milestone sale is older than the crossing window" do
    sell(3, at: 10.days.ago)
    sell(1)

    expect(due).to be_empty
  end

  it "skips a first-milestone seller who already has a risk decision" do
    sell(3)
    review

    expect(due).to be_empty
  end

  it "skips a seller reviewed after the previous milestone was crossed" do
    sell(3, at: 10.days.ago)
    review(at: 5.days.ago)
    sell(2)

    expect(due).to be_empty
  end

  it "reports a seller whose last review predates the previous milestone" do
    review(at: 20.days.ago)
    sell(3, at: 10.days.ago)
    sell(2)

    expect(due.first).to include(milestone: 5)
    expect(due.first[:last_reviewed_at]).to be_within(1.minute).of(20.days.ago)
  end

  it "does not count a reset to not_reviewed as a review" do
    sell(3)
    review(type: Comment::COMMENT_TYPE_NOT_REVIEWED)

    expect(due.map { |s| s[:seller_id] }).to eq([seller.id])
  end

  it "does not count failed purchases toward a milestone" do
    sell(2)
    create(:failed_purchase, link: product)

    expect(due).to be_empty
  end
end
