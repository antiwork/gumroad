# frozen_string_literal: true

require "spec_helper"

describe DefaultAlwaysOnWorkflowsGeneratorService do
  let(:seller) { create(:named_seller) }

  before { allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(true) }

  it "creates a cross-sell and a two-email win-back workflow as drafts" do
    expect { described_class.new(seller:).generate }.to change { seller.workflows.count }.by(2)

    cross_sell, win_back = seller.workflows.order(:id).to_a
    expect([cross_sell, win_back]).to all(be_seller_type)
    expect([cross_sell, win_back]).to all(have_attributes(published_at: nil, first_published_at: nil))
    expect([cross_sell, win_back].flat_map(&:installments)).to all(have_attributes(published_at: nil))
    expect(cross_sell.installments.map { |i| i.installment_rule.displayable_time_duration }).to eq([7])
    expect(win_back.installments.map { |i| i.installment_rule.displayable_time_duration }.sort).to eq([90, 180])
    expect(win_back.installments.first.installment_rule.time_period).to eq(InstallmentRule::DAY)
  end

  it "keeps the templates scoped to future customers if the seller publishes them" do
    described_class.new(seller:).generate

    seller.workflows.each do |workflow|
      expect(workflow.installments).to all(have_attributes(is_for_new_customers_of_workflow: true))
    end
  end

  it "does not reach followers, who never bought anything" do
    described_class.new(seller:).generate

    # Follower#schedule_workflow_jobs picks up follower_or_audience_type workflows.
    expect(seller.workflows.follower_or_audience_type).to be_empty
  end

  it "does not create them twice, and not again after the seller deleted them" do
    described_class.new(seller:).generate
    expect { described_class.new(seller:).generate }.not_to change { Workflow.count }

    seller.workflows.each(&:mark_deleted!)
    expect { described_class.new(seller:).generate }.not_to change { Workflow.count }
  end

  it "leaves them unpublished when the seller cannot send email yet" do
    allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(false)
    described_class.new(seller:).generate
    expect(seller.workflows.published).to be_empty
    expect(seller.workflows.count).to eq(2)
  end

  it "does not publish the drafts at a later payout even after the seller can send email" do
    allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(false)
    described_class.new(seller:).generate
    expect(seller.workflows.published).to be_empty

    allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(true)
    expect { described_class.new(seller:).generate }.not_to change { Workflow.count }
    expect(seller.workflows.published).to be_empty
  end

  it "lets the seller publish a chosen template without turning on the other one" do
    described_class.new(seller:).generate
    seller.workflows.find_by!(name: "Post-purchase cross-sell").publish!

    expect(seller.workflows.published.pluck(:name)).to eq(["Post-purchase cross-sell"])
    expect(seller.workflows.find_by!(name: "Win-back").first_published_at).to be_nil

    described_class.new(seller:).generate
    expect(seller.workflows.published.pluck(:name)).to eq(["Post-purchase cross-sell"])
  end

  it "generates for a seller whose json_data column is NULL, even when a payout read already loaded it" do
    seller.update_column(:json_data, nil)

    # The payout batch reads the seller's minimum off the very instance it is about to pay, and
    # Payment.create!(user:) then caches it, so it reaches this service as payment.user. Reading a
    # NULL json_data column is not a change, so that instance stays lockable (concerns/json_data.rb).
    reloaded = User.find(seller.id)
    reloaded.minimum_payout_amount_cents
    expect(reloaded.changed?).to be(false)

    expect { described_class.new(seller: reloaded).generate }.to change { Workflow.count }.by(2)
  end

  it "does not republish a template the seller unpublished" do
    described_class.new(seller:).generate
    seller.workflows.each do |workflow|
      workflow.publish!
      workflow.unpublish!
    end
    expect(seller.workflows.published).to be_empty

    expect { described_class.new(seller:).generate }.not_to change { Workflow.count }
    expect(seller.workflows.published).to be_empty
  end

  it "does not bring back a template the seller deleted" do
    allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(false)
    described_class.new(seller:).generate
    seller.workflows.find_by(name: "Win-back").mark_deleted!

    allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(true)
    described_class.new(seller:).generate
    expect(seller.workflows.published).to be_empty
    expect(seller.workflows.alive.pluck(:name)).to eq(["Post-purchase cross-sell"])
  end

  it "creates drafts without sending or moderating the platform's own copy" do
    allow(ContentModeration::ModerateRecordService).to receive(:check).and_return(
      Struct.new(:passed, :reasons, :empty_storefront).new(false, ["adult_content: flagged"], false)
    )

    expect { described_class.new(seller:).generate }.to change { seller.workflows.count }.by(2)
    expect(seller.workflows.published).to be_empty
    expect(ContentModeration::ModerateRecordService).not_to have_received(:check)
  end

  it "lets the seller publish an unedited platform template without moderating its brand" do
    described_class.new(seller:).generate
    workflow = seller.workflows.find_by!(name: "Win-back")
    allow(ContentModeration::ModerateRecordService).to receive(:check).and_return(
      Struct.new(:passed, :reasons, :empty_storefront).new(false, ["adult_content: flagged"], false)
    )

    expect { workflow.publish! }.not_to raise_error
    expect(workflow.reload.published_at).to be_present
    expect(ContentModeration::ModerateRecordService).not_to have_received(:check)
  end

  it "moderates a seller's edit when they choose to publish the draft" do
    described_class.new(seller:).generate
    workflow = seller.workflows.find_by!(name: "Win-back")
    installment = workflow.installments.first
    installment.update!(message: "<p>now the seller's own words</p>")
    allow(ContentModeration::ModerateRecordService).to receive(:check).and_return(
      Struct.new(:passed, :reasons, :empty_storefront).new(false, ["adult_content: flagged"], false)
    )

    expect { workflow.publish! }.to raise_error(ActiveRecord::RecordInvalid)
    expect(ContentModeration::ModerateRecordService).to have_received(:check).with(installment, :post)
    expect(workflow.reload.published_at).to be_nil
  end

  it "keeps unconfirmed sellers' templates as drafts even after confirmation and another payout" do
    seller.update_columns(confirmed_at: nil)

    expect { described_class.new(seller:).generate }.to change { seller.workflows.count }.by(2)
    expect(seller.workflows.reload.published).to be_empty

    seller.update_columns(confirmed_at: Time.current)
    expect { described_class.new(seller:).generate }.not_to change { Workflow.count }
    expect(seller.workflows.published).to be_empty
  end

  describe "a seller whose customer audience is over the sending limit" do
    before do
      create_list(:audience_member, Installment::SENDING_LIMIT + 1, seller:, purchases: [{}])
      index_model_records(AudienceMember)
      allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(false)
    end

    it "creates the drafts without raising, and leaves them unpublished at a later payout" do
      expect(AudienceMember.filter_count(seller_id: seller.id, params: { type: "customer" }, limit: Installment::SENDING_LIMIT + 1)).to eq(Installment::SENDING_LIMIT + 1)
      expect(seller.sales_cents_total).to be < Installment::MINIMUM_SALES_CENTS_VALUE

      expect { described_class.new(seller:).generate }.not_to raise_error
      expect(seller.workflows.count).to eq(2)
      expect(seller.workflows.published).to be_empty

      allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(true)
      expect { described_class.new(seller:).generate }.not_to change { Workflow.count }
      expect(seller.workflows.published).to be_empty
    end
  end

  it "does nothing for a suspended seller" do
    allow(seller).to receive(:suspended?).and_return(true)
    expect { described_class.new(seller:).generate }.not_to change { Workflow.count }
  end

  describe "win-back send check" do
    it "skips a buyer who bought again after the purchase" do
      described_class.new(seller:).generate
      win_back = seller.workflows.find_by(name: "Win-back")
      product = create(:product, user: seller)
      first = create(:free_purchase, link: product, email: "b@example.com")
      first.update_column(:created_at, 100.days.ago)
      expect(win_back.applies_to_purchase?(first)).to be(true)
      create(:free_purchase, link: product, email: "b@example.com")
      expect(win_back.applies_to_purchase?(first)).to be(false)
    end
  end
end
