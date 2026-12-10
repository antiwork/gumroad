# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"

describe Api::Internal::RelaunchesController do
  let(:seller) { create(:user) }
  let!(:product) { create(:product, user: seller, price_cents: 20_00) }

  include_context "with user signed in as admin for seller"

  before do
    create(:payment_completed, user: seller)
    create(:audience_member, seller:)
    allow_any_instance_of(User).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE)
    # The endpoint's job is the code, the draft and the schedule; the drafted copy has its own specs.
    allow_any_instance_of(Ai::RelaunchEmailCopyGeneratorService).to receive(:generate).and_return(nil)
  end

  describe "POST create" do
    context "when the relaunch feature is off" do
      it "responds with 404 and creates nothing" do
        post :create, as: :json

        expect(response).to have_http_status(:not_found)
        expect(seller.offer_codes.count).to eq(0)
        expect(seller.installments.count).to eq(0)
      end
    end

    context "when the relaunch feature is on for the seller" do
      before do
        # Relaunch reaches only sellers the nightly pass froze a coin for, so the seller is in the
        # cohort as treatment before the flag is on for them.
        create(:marketing_holdout_assignment, user: seller, program: Marketing::HoldoutAssignment::RELAUNCH_V1, marketing_holdout: false)
        Feature.activate_user(RelaunchDraftService::FEATURE, seller)
      end

      # The coin is frozen at trigger and read here: a seller the pass held out is in the trial's
      # control arm, so no draft, no code and no model call may reach them (gp#5664).
      context "when the seller is in the relaunch holdout" do
        before do
          Marketing::HoldoutAssignment.where(user_id: seller.id, program: Marketing::HoldoutAssignment::RELAUNCH_V1).delete_all
          create(:marketing_holdout_assignment, user: seller, program: Marketing::HoldoutAssignment::RELAUNCH_V1, marketing_holdout: true)
        end

        it "responds with 404, creates nothing and drafts no copy" do
          expect(Ai::RelaunchEmailCopyGeneratorService).not_to receive(:new)

          post :create, as: :json

          expect(response).to have_http_status(:not_found)
          expect(seller.installments.count).to eq(0)
          expect(seller.offer_codes.count).to eq(0)
        end
      end

      it "responds with 404 when signed out" do
        sign_out :user

        post :create, as: :json

        expect(response).to have_http_status(:not_found)
        expect(seller.installments.count).to eq(0)
      end

      it_behaves_like "authorize called for action", :post, :create do
        let(:record) { Installment }
        let(:request_format) { :json }
      end

      it_behaves_like "authorize called for action", :post, :create do
        let(:record) { OfferCode }
        let(:policy_klass) { Checkout::OfferCodePolicy }
        let(:request_format) { :json }
      end

      it "creates the offer code and a draft, and sends nothing" do
        post :create, as: :json

        expect(response).to have_http_status(:created)
        offer_code = seller.offer_codes.sole
        installment = seller.installments.sole
        expect(response.parsed_body).to eq(
          "success" => true,
          "installment" => { "id" => installment.external_id, "subject" => installment.name, "state" => "draft", "scheduled_send_at" => nil },
          "offer_code" => {
            "id" => offer_code.external_id,
            "code" => "comeback25",
            "amount_percentage" => 25,
            "expires_at" => offer_code.expires_at.iso8601,
          },
          "suggested_send_at" => (offer_code.expires_at - 72.hours).in_time_zone(seller.timezone).iso8601
        )
        expect(installment.published_at).to be_nil
        expect(installment.installment_rule).to be_nil
        expect(PublishScheduledPostJob.jobs.size).to eq(0)
        expect(SendPostBlastEmailsJob.jobs.size).to eq(0)
        expect(PostEmailBlast.count).to eq(0)
      end

      describe "a send time the seller names" do
        let(:send_at) { 2.days.from_now.change(usec: 0) }

        it "stores the schedule and enqueues the publish for that moment" do
          post :create, params: { scheduled_send_at: send_at.iso8601, two_factor_token: User::DEFAULT_AUTH_TOKEN }, as: :json

          expect(response).to have_http_status(:created)
          installment = seller.installments.sole
          expect(installment.display_type).to eq("scheduled")
          expect(installment.installment_rule.to_be_published_at).to eq(send_at)
          expect(response.parsed_body["installment"]["scheduled_send_at"]).to eq(send_at.iso8601)
          expect(response.parsed_body["installment"]["state"]).to eq("scheduled")
          expect(PublishScheduledPostJob.jobs.size).to eq(1)
          expect(SendPostBlastEmailsJob.jobs.size).to eq(0)
        end

        it "ends the code after the chosen send, not the suggestion" do
          post :create, params: { scheduled_send_at: send_at.iso8601, two_factor_token: User::DEFAULT_AUTH_TOKEN }, as: :json

          expect(seller.offer_codes.sole.expires_at).to eq(send_at + 72.hours)
        end

        context "re-authentication" do
          it "asks for a code, emails one and creates nothing when none is given" do
            expect do
              post :create, params: { scheduled_send_at: send_at.iso8601 }, as: :json
            end.to have_enqueued_mail(TwoFactorAuthenticationMailer, :authentication_token)

            expect(response).to have_http_status(:forbidden)
            expect(response.parsed_body).to include("error_code" => "reauth_required", "two_factor_method" => "email")
            expect(seller.installments.count).to eq(0)
            expect(seller.offer_codes.count).to eq(0)
            expect(PublishScheduledPostJob.jobs.size).to eq(0)
          end

          it "refuses a wrong code and creates nothing" do
            post :create, params: { scheduled_send_at: send_at.iso8601, two_factor_token: "123456" }, as: :json

            expect(response).to have_http_status(:forbidden)
            expect(response.parsed_body["error_code"]).to eq("reauth_invalid")
            expect(seller.installments.count).to eq(0)
            expect(PublishScheduledPostJob.jobs.size).to eq(0)
          end

          it "needs no code for a draft" do
            post :create, as: :json

            expect(response).to have_http_status(:created)
          end
        end

        context "when the payout account changed recently" do
          it "refuses the schedule and creates nothing" do
            create(:ach_account, user: seller)

            post :create, params: { scheduled_send_at: send_at.iso8601, two_factor_token: User::DEFAULT_AUTH_TOKEN }, as: :json

            expect(response).to have_http_status(:unprocessable_entity)
            expect(response.parsed_body["error_code"]).to eq("payout_recently_changed")
            expect(seller.installments.count).to eq(0)
            expect(seller.offer_codes.count).to eq(0)
          end

          it "still saves a draft" do
            create(:ach_account, user: seller)

            post :create, as: :json

            expect(response).to have_http_status(:created)
          end

          it "allows the schedule once the change is older than the hold" do
            create(:ach_account, user: seller, created_at: 31.days.ago)

            post :create, params: { scheduled_send_at: send_at.iso8601, two_factor_token: User::DEFAULT_AUTH_TOKEN }, as: :json

            expect(response).to have_http_status(:created)
          end
        end

        bad_send_times = [
          1.hour.ago.iso8601,
          31.days.from_now.iso8601,
          "next tuesday",
          # Offset-less, inside the window: the only reason to refuse it is the missing offset.
          2.days.from_now.strftime("%Y-%m-%dT%H:%M:%S"),
        ]

        bad_send_times.each do |bad|
          it "refuses a send time of #{bad} and creates nothing" do
            post :create, params: { scheduled_send_at: bad.to_s, two_factor_token: User::DEFAULT_AUTH_TOKEN }, as: :json

            expect(response).to have_http_status(:unprocessable_entity)
            expect(response.parsed_body["error_code"]).to eq("invalid_schedule")
            expect(seller.installments.count).to eq(0)
            expect(seller.offer_codes.count).to eq(0)
            expect(PublishScheduledPostJob.jobs.size).to eq(0)
          end
        end
      end

      it "passes the seller's choices through" do
        post :create, params: { discount_percent: 0, expires_in_hours: 96, not_purchased_since: "2026-01-01" }, as: :json

        expect(response).to have_http_status(:created)
        expect(response.parsed_body["offer_code"]).to be_nil
        expect(seller.offer_codes.count).to eq(0)
        expect(seller.installments.sole.json_filters[:not_purchased_since]).to eq(Date.new(2026, 1, 1))
      end

      it "responds with 422 and the reason when the seller is not eligible" do
        seller.audience_members.delete_all

        post :create, as: :json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to eq(
          "success" => false,
          "error" => "You don't have any customers or followers to email yet.",
          "error_code" => "no_audience"
        )
      end

      it "responds with 422 for a discount outside the allowed set" do
        post :create, params: { discount_percent: 90 }, as: :json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error_code"]).to eq("invalid_discount")
        expect(seller.offer_codes.count).to eq(0)
      end
    end
  end
end
