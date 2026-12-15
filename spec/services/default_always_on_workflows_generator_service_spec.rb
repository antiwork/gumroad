# frozen_string_literal: true

require "spec_helper"

describe DefaultAlwaysOnWorkflowsGeneratorService do
  let(:seller) { create(:named_seller) }

  before { allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(true) }

  it "creates and publishes a cross-sell and a two-email win-back workflow" do
    expect { described_class.new(seller:).generate }.to change { seller.workflows.count }.by(2)

    cross_sell, win_back = seller.workflows.order(:id).to_a
    expect([cross_sell, win_back]).to all(be_seller_type)
    expect([cross_sell, win_back]).to all(satisfy { |w| w.published_at.present? })
    expect(cross_sell.installments.map { |i| i.installment_rule.displayable_time_duration }).to eq([7])
    expect(win_back.installments.map { |i| i.installment_rule.displayable_time_duration }.sort).to eq([90, 180])
    expect(win_back.installments.first.installment_rule.time_period).to eq(InstallmentRule::DAY)
  end

  it "does not email the seller's existing customers when it publishes" do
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

  it "publishes the drafts at a later payout once the seller can send email" do
    allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(false)
    described_class.new(seller:).generate
    expect(seller.workflows.published).to be_empty

    allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(true)
    expect { described_class.new(seller:).generate }.not_to change { Workflow.count }
    expect(seller.workflows.published.count).to eq(2)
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
    seller.workflows.each(&:unpublish!)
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
    expect(seller.workflows.published.map(&:name)).to eq(["Post-purchase cross-sell"])
  end

  it "publishes the templates even when moderation blocks the copy the platform wrote" do
    # The template text carries the seller's display name and storefront URL, so a seller
    # whose brand reads as adult makes the model flag Gumroad's own copy. Blocking it rolled
    # the whole generation back on every payout, so the seller never got the workflows and
    # the same failure repeated at each payout (GUMROAD-2E1, 2026-12-10).
    allow(ContentModeration::ModerateRecordService).to receive(:check).and_return(
      Struct.new(:passed, :reasons, :empty_storefront).new(false, ["adult_content: flagged"], false)
    )

    expect { described_class.new(seller:).generate }.to change { seller.workflows.published.count }.from(0).to(2)
    expect(seller.workflows.flat_map { |workflow| workflow.installments.pluck(:published_at) }).to all(be_present)
  end

  it "still moderates the seller's own edit of a generated template" do
    described_class.new(seller:).generate
    installment = seller.workflows.find_by(name: "Win-back").installments.first
    allow(ContentModeration::ModerateRecordService).to receive(:check).and_return(
      Struct.new(:passed, :reasons, :empty_storefront).new(false, ["adult_content: flagged"], false)
    )

    installment.message = "<p>now the seller's own words</p>"
    expect(installment.save).to be(false)
    expect(installment.errors.full_messages.to_sentence).to include("looks like it contains adult content")
  end

  describe "a draft the seller edited before it was published" do
    let(:flagged) { Struct.new(:passed, :reasons, :empty_storefront).new(false, ["adult_content: flagged"], false) }
    let(:passed) { Struct.new(:passed, :reasons, :empty_storefront).new(true, [], false) }

    before do
      allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(false)
      described_class.new(seller:).generate
      allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(true)
    end

    def edit_win_back_draft
      installment = seller.workflows.find_by(name: "Win-back").installments.alive.first
      # A draft email is saved without the moderation check, so this edit is not checked here.
      installment.update!(message: "<p>now the seller's own words</p>")
      installment
    end

    it "moderates the edited workflow at the later publish and keeps it a draft when the check refuses it" do
      edited = edit_win_back_draft
      allow(ContentModeration::ModerateRecordService).to receive(:check).and_return(flagged)

      expect { described_class.new(seller:).generate }.not_to raise_error

      expect(ContentModeration::ModerateRecordService).to have_received(:check).with(edited, :post)
      expect(seller.workflows.find_by(name: "Win-back").reload.published_at).to be_nil
      expect(Installment.where(workflow: seller.workflows.find_by(name: "Win-back")).alive.pluck(:published_at)).to all(be_nil)
      # The unedited template still publishes with moderation skipped.
      expect(seller.workflows.find_by(name: "Post-purchase cross-sell").reload.published_at).to be_present
    end

    it "publishes the edited workflow when the check passes it" do
      edit_win_back_draft
      allow(ContentModeration::ModerateRecordService).to receive(:check).and_return(passed)

      expect { described_class.new(seller:).generate }.to change { seller.workflows.published.count }.from(0).to(2)
      expect(ContentModeration::ModerateRecordService).to have_received(:check).twice
    end

    it "publishes the next time once the seller fixes a refused edit" do
      edited = edit_win_back_draft
      allow(ContentModeration::ModerateRecordService).to receive(:check).and_return(flagged)
      described_class.new(seller:).generate

      edited.reload.update!(message: "<p>a clean message</p>")
      allow(ContentModeration::ModerateRecordService).to receive(:check).and_return(passed)
      described_class.new(seller:).generate

      expect(seller.workflows.published.count).to eq(2)
    end

    it "keeps skipping moderation for drafts the seller did not edit" do
      allow(ContentModeration::ModerateRecordService).to receive(:check).and_return(flagged)

      expect { described_class.new(seller:).generate }.to change { seller.workflows.published.count }.from(0).to(2)
      expect(ContentModeration::ModerateRecordService).not_to have_received(:check)
    end
  end

  it "waits for the seller to confirm their email before it publishes, then publishes at a later payout" do
    # An unconfirmed seller can pass the email-eligibility gate on completed payouts alone, and
    # Installment#publish! refuses to publish for them. The raise rolled the whole generation back
    # on every payout, so the seller never got the workflows (GUMROAD-2E5, 2026-12-10).
    seller.update_columns(confirmed_at: nil)

    expect { described_class.new(seller:).generate }.to change { seller.workflows.count }.by(2)
    expect(seller.workflows.reload.published).to be_empty

    seller.update_columns(confirmed_at: Time.current)
    expect { described_class.new(seller:).generate }.not_to change { Workflow.count }
    expect(seller.workflows.published.count).to eq(2)
  end

  describe "a seller whose customer audience is over the sending limit" do
    before do
      create_list(:audience_member, Installment::SENDING_LIMIT + 1, seller:, purchases: [{}])
      index_model_records(AudienceMember)
      allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(false)
    end

    it "creates the drafts without raising, and publishes them at a later payout" do
      expect(AudienceMember.filter_count(seller_id: seller.id, params: { type: "customer" }, limit: Installment::SENDING_LIMIT + 1)).to eq(Installment::SENDING_LIMIT + 1)
      expect(seller.sales_cents_total).to be < Installment::MINIMUM_SALES_CENTS_VALUE

      expect { described_class.new(seller:).generate }.not_to raise_error
      expect(seller.workflows.count).to eq(2)
      expect(seller.workflows.published).to be_empty

      allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(true)
      expect { described_class.new(seller:).generate }.not_to change { Workflow.count }
      expect(seller.workflows.published.count).to eq(2)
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
