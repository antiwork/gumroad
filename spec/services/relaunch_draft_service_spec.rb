# frozen_string_literal: true

require "spec_helper"

describe RelaunchDraftService do
  let(:seller) { create(:user, timezone: "Eastern Time (US & Canada)") }
  let!(:product) { create(:product, user: seller, name: "Field notes", price_cents: 20_00) }
  let(:now) { Time.utc(2027, 1, 4, 15) }
  let(:options) { {} }
  let(:result) { described_class.new(seller:, now:, **options).process }

  before do
    create(:payment_completed, user: seller)
    create(:audience_member, seller:)
    allow(seller).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE)
    # No model in the default examples: every one of them asserts the draft this service composes
    # itself, and a real call would make them depend on a key and a network.
    allow_any_instance_of(Ai::RelaunchEmailCopyGeneratorService).to receive(:generate).and_return(nil)
  end

  around { |example| travel_to(now) { example.run } }

  describe "#process" do
    it "creates a 25% shop-wide code and a draft to the whole audience by default" do
      expect { result }.to change { seller.offer_codes.count }.by(1).and change { seller.installments.count }.by(1)

      expect(result).to be_success
      expect(result.offer_code).to have_attributes(
        code: "comeback25",
        amount_percentage: 25,
        amount_cents: nil,
        universal: true,
        auto_apply: false,
        valid_at: now,
        expires_at: result.suggested_send_at + 72.hours
      )
      expect(result.installment).to have_attributes(
        installment_type: Installment::AUDIENCE_TYPE,
        send_emails: true,
        shown_on_profile: false,
        published_at: nil,
        ready_to_publish: false,
        not_purchased_since: nil,
        name: "25% off everything until January 8"
      )
      expect(result.installment.message).to include("comeback25", product.long_url(code: "comeback25"), "Field notes")
    end

    it "marks the draft as the staged relaunch send" do
      expect(result.installment).to be_relaunch
      expect(Installment.find(result.installment.id)).to be_relaunch
      expect(result.installment.relaunch_offer_ends_at).to eq(result.offer_code.expires_at.to_i)
      expect(result.installment.relaunch_offer_code_id).to eq(result.offer_code.id)
    end

    it "leaves the draft unsent and unscheduled" do
      result

      expect(result.installment.display_type).to eq("draft")
      expect(result.installment.installment_rule).to be_nil
      expect(PostEmailBlast.count).to eq(0)
      expect(PublishScheduledPostJob.jobs.size).to eq(0)
      expect(SendPostBlastEmailsJob.jobs.size).to eq(0)
      expect(ActionMailer::Base.deliveries).to be_empty
    end

    it "suggests the next morning in the seller's timezone without storing a schedule" do
      expect(result.suggested_send_at).to eq(ActiveSupport::TimeZone[seller.timezone].local(2027, 1, 5, 10))
    end

    describe "the drafted copy" do
      it "puts the model's paragraphs in the body without touching the offer line or the links" do
        allow(Ai::RelaunchEmailCopyGeneratorService).to receive(:new)
          .and_return(instance_double(Ai::RelaunchEmailCopyGeneratorService, generate: ["Back at the desk again.", "There are new pages in the notebook."]))

        expect(result.installment.message).to eq(
          "<p>It's been a while. Until January 8, everything in my store is 25% off with the code <strong>comeback25</strong>.</p>" \
          "<p>Back at the desk again.</p><p>There are new pages in the notebook.</p>" \
          "<p><a href=\"#{ERB::Util.html_escape(product.long_url(code: "comeback25"))}\">Field notes</a></p>"
        )
      end

      # The model gets the store, never the offer: a percentage or a code it writes must not reach the
      # draft, which is why only its paragraphs are read.
      it "passes the seller's published products and nothing about the offer" do
        allow(Ai::RelaunchEmailCopyGeneratorService).to receive(:new).and_call_original
        allow(GlobalConfig).to receive(:get).with("OPENAI_ACCESS_TOKEN").and_return(nil)

        result

        expect(Ai::RelaunchEmailCopyGeneratorService).to have_received(:new).with(
          seller:, products: [product]
        )
      end

      it "keeps the plain draft when the generator has nothing" do
        allow(Ai::RelaunchEmailCopyGeneratorService).to receive(:new)
          .and_return(instance_double(Ai::RelaunchEmailCopyGeneratorService, generate: nil))

        expect(result.installment.message).to start_with("<p>It's been a while.")
        expect(result.installment.message).to include("<strong>comeback25</strong>", product.long_url(code: "comeback25"))
      end

      it "escapes a paragraph rather than trusting it as HTML" do
        allow(Ai::RelaunchEmailCopyGeneratorService).to receive(:new)
          .and_return(instance_double(Ai::RelaunchEmailCopyGeneratorService, generate: ["<script>alert(1)</script> back soon"]))

        expect(result.installment.message).to include("&lt;script&gt;alert(1)&lt;/script&gt; back soon")
        expect(result.installment.message).not_to include("<script>")
      end

      it "drafts the copy once for a call, not once per render" do
        generator = instance_double(Ai::RelaunchEmailCopyGeneratorService, generate: ["Once."])
        allow(Ai::RelaunchEmailCopyGeneratorService).to receive(:new).and_return(generator)

        result

        expect(generator).to have_received(:generate).once
      end
    end

    describe "a send time the seller names" do
      let(:send_at) { 2.days.from_now.change(usec: 0) }
      let(:options) { { scheduled_send_at: send_at.iso8601 } }

      it "stores the schedule and enqueues the publish, still without sending" do
        expect(result).to be_success

        installment = result.installment
        expect(installment.display_type).to eq("scheduled")
        expect(installment.installment_rule.to_be_published_at).to eq(send_at)
        expect(result.scheduled_send_at).to eq(send_at)
        expect(PublishScheduledPostJob.jobs.size).to eq(1)
        expect(PostEmailBlast.count).to eq(0)
        expect(SendPostBlastEmailsJob.jobs.size).to eq(0)
        expect(ActionMailer::Base.deliveries).to be_empty
      end

      it "books the two Relaunch follow-ups off the stored schedule, without sending them" do
        result

        expect(RelaunchFollowupJob.jobs.size).to eq(2)
        booked = RelaunchFollowupJob.jobs.to_h { [_1["args"][1], Time.at(_1["at"])] }
        sale_ends_at = send_at + 72.hours
        expect(booked[PostEmailBlast::RECIPIENT_FILTER_UNOPENED]).to be_within(1.second).of(send_at + 24.hours)
        expect(booked[PostEmailBlast::RECIPIENT_FILTER_OPENED_NO_CLICK]).to be_within(1.second).of(sale_ends_at - 1.day)
        expect(PostEmailBlast.count).to eq(0)
        expect(ActionMailer::Base.deliveries).to be_empty
      end

      it "still saves the draft when the follow-ups cannot be booked" do
        allow(RelaunchFollowupScheduleService).to receive(:schedule_for).and_raise(StandardError.new("queue down"))
        allow(ErrorNotifier).to receive(:notify)

        expect(result).to be_success
        expect(result.installment).to be_persisted
        expect(ErrorNotifier).to have_received(:notify)
      end

      it "runs the sale from the chosen send rather than the suggestion" do
        sale_end = send_at + 72.hours

        expect(result.offer_code.expires_at).to eq(sale_end)
        expect(result.installment.name).to eq("25% off everything until #{sale_end.in_time_zone(seller.timezone).strftime("%B %-d")}")
      end

      it "keeps the seller's own zone when the time carries an offset" do
        result = described_class.new(seller:, now:, scheduled_send_at: "2027-01-06T09:30:00-08:00").process

        expect(result.scheduled_send_at).to eq(Time.utc(2027, 1, 6, 17, 30))
      end

      # Past, past the window, unparseable, and offset-less: the last would otherwise be read in the
      # app's zone instead of the seller's and mail the audience hours from the moment they picked.
      ["2027-01-03T10:00:00Z", "2027-02-10T10:00:00Z", "next tuesday", "2027-01-05T10:00:00"].each do |bad|
        it "refuses #{bad} and creates nothing" do
          result = described_class.new(seller:, now:, scheduled_send_at: bad.to_s).process

          expect(result).not_to be_success
          expect(result.error_code).to eq(:invalid_schedule)
          expect(seller.installments.count).to eq(0)
          expect(seller.offer_codes.count).to eq(0)
          expect(PublishScheduledPostJob.jobs.size).to eq(0)
        end
      end
    end

    context "when the seller picks no discount" do
      let(:options) { { discount_percent: "0" } }

      it "creates the draft without an offer code" do
        expect { result }.to change { seller.installments.count }.by(1)

        expect(result).to be_success
        expect(result.offer_code).to be_nil
        expect(result.installment.relaunch_offer_ends_at).to be_nil
        expect(seller.offer_codes.count).to eq(0)
        expect(result.installment.name).to eq("It's been a while")
        expect(result.installment.message).to include(product.long_url)
        expect(result.installment.message).not_to include("% off")
      end
    end

    [20, 30].each do |percent|
      it "creates a #{percent}% code when the seller picks it" do
        result = described_class.new(seller:, now:, discount_percent: percent).process

        expect(result.offer_code).to have_attributes(code: "comeback#{percent}", amount_percentage: percent)
      end
    end

    it "rejects a discount the seller cannot pick" do
      result = described_class.new(seller:, now:, discount_percent: 50).process

      expect(result).not_to be_success
      expect(result.error_code).to eq(:invalid_discount)
      expect(seller.offer_codes.count).to eq(0)
      expect(seller.installments.count).to eq(0)
    end

    it "ends the code after the chosen number of hours" do
      result = described_class.new(seller:, now:, expires_in_hours: 168).process

      expect(result.offer_code.expires_at).to eq(result.suggested_send_at + 7.days)
    end

    [71, 169, "soon"].each do |hours|
      it "rejects an expiry of #{hours.inspect} hours" do
        result = described_class.new(seller:, now:, expires_in_hours: hours).process

        expect(result.error_code).to eq(:invalid_expiry)
        expect(seller.offer_codes.count).to eq(0)
      end
    end

    context "with a not_purchased_since date" do
      let(:options) { { not_purchased_since: "2026-01-01" } }

      it "saves it as the draft's segment filter" do
        expect(result).to be_success
        expect(result.installment.json_filters[:not_purchased_since]).to eq(Date.new(2026, 1, 1))
        expect(result.installment.audience_members_filter_params[:not_purchased_since]).to be_present
      end
    end

    it "rejects a not_purchased_since value that is not a date" do
      result = described_class.new(seller:, now:, not_purchased_since: "last year").process

      expect(result.error_code).to eq(:invalid_segment)
      expect(seller.installments.count).to eq(0)
    end

    it "picks another code when the seller already has a live one with that name" do
      create(:universal_offer_code, user: seller, code: "comeback25", amount_cents: nil, amount_percentage: 10)

      expect(result).to be_success
      expect(result.offer_code.code).to match(/\Acomeback25-[a-z0-9]{6}\z/)
    end

    it "creates nothing when the discount would price a product below the minimum" do
      create(:product, user: seller, price_cents: 1_00)

      expect(result).not_to be_success
      expect(result.error_code).to eq(:offer_code_invalid)
      expect(seller.offer_codes.count).to eq(0)
      expect(seller.installments.count).to eq(0)
    end

    it "rolls the offer code back when the draft cannot be saved" do
      allow_any_instance_of(SaveInstallmentService).to receive(:process).and_return(false)
      allow_any_instance_of(SaveInstallmentService).to receive(:error).and_return("Nope")

      expect(result).to have_attributes(success?: false, error: "Nope", error_code: :draft_invalid)
      expect(seller.offer_codes.count).to eq(0)
    end

    describe "eligibility" do
      it "refuses a seller under the $100 send gate" do
        allow(seller).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE - 1)

        expect(result.error_code).to eq(:send_gate)
        expect(seller.installments.count).to eq(0)
      end

      it "refuses a seller without a completed payout" do
        seller.payments.delete_all

        expect(result.error_code).to eq(:send_gate)
      end

      it "refuses a seller whose only product is unpublished" do
        product.update!(purchase_disabled_at: Time.current)

        expect(result.error_code).to eq(:no_published_product)
      end

      it "refuses a seller with no audience" do
        seller.audience_members.delete_all

        expect(result.error_code).to eq(:no_audience)
        expect(seller.offer_codes.count).to eq(0)
      end
    end
  end

  describe ".enabled_for?" do
    it "is off until the flag is turned on for the seller" do
      create(:marketing_holdout_assignment, user: seller, program: Marketing::HoldoutAssignment::RELAUNCH_V1, marketing_holdout: false)
      expect(described_class.enabled_for?(seller)).to eq(false)

      Feature.activate_user(described_class::FEATURE, seller)

      expect(described_class.enabled_for?(seller)).to eq(true)
    end

    it "stays off for a seller the Relaunch cohort has not reached, even with the flag on for everyone" do
      Feature.activate(described_class::FEATURE)

      expect(described_class.enabled_for?(seller)).to eq(false)
    end
  end
end
