# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"

describe CommissionsController, :vcr do
  let(:seller) { create(:named_seller, :eligible_for_service_products) }
  let(:pundit_user) { SellerContext.new(user: seller, seller:) }
  let(:commission) { create(:commission, deposit_purchase: create(:purchase, seller:, link: create(:commission_product, user: seller), price_cents: 100, displayed_price_cents: 100, credit_card: create(:credit_card))) }

  include_context "with user signed in as admin for seller"

  describe "PUT update" do
    it_behaves_like "authorize called for action", :put, :update do
      let(:policy_klass) { CommissionPolicy }
      let(:record) { commission }
      let(:request_params) { { id: commission.external_id } }
    end

    it "allows in-progress commissions to attach new files and purge old files" do
      allow_any_instance_of(ActiveStorage::Blob).to receive(:purge).and_return(nil)

      commission.files.attach(file_fixture("test.png"))

      file = fixture_file_upload("test.pdf")
      blob = ActiveStorage::Blob.create_and_upload!(io: file, filename: "test.pdf")

      expect do
        put :update, params: { id: commission.external_id, file_signed_ids: [blob.signed_id] }, as: :json
      end.to_not change { commission.reload.files.count }

      expect(response).to be_successful
      expect(response).to have_http_status(:no_content)
      expect(commission.files.first.filename).to eq("test.pdf")
    end

    it "keeps a file whose blob comes back under a different signed ID" do
      allow_any_instance_of(ActiveStorage::Blob).to receive(:purge).and_return(nil)
      kept = commission.files.attach(file_fixture("test.png")).first
      new_blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("test.pdf"), filename: "test.pdf")
      # Same blob, different string, as after a change to the verifier options.
      resigned_id = kept.blob.signed_id(expires_in: 1.hour)
      expect(resigned_id).not_to eq(kept.signed_id)

      put :update, params: { id: commission.external_id, file_signed_ids: [resigned_id, new_blob.signed_id] }, as: :json

      expect(response).to have_http_status(:no_content)
      expect(commission.reload.files.map(&:id)).to include(kept.id)
      expect(commission.files.map(&:blob_id)).to contain_exactly(kept.blob_id, new_blob.id)
    end

    it "refuses an unverifiable signed ID before purging any file" do
      allow_any_instance_of(ActiveStorage::Blob).to receive(:purge).and_return(nil)
      commission.files.attach(file_fixture("test.png"))

      expect do
        put :update, params: { id: commission.external_id, file_signed_ids: ["tampered"] }, as: :json
      end.to raise_error(ActiveSupport::MessageVerifier::InvalidSignature)

      expect(commission.reload.files.count).to eq(1)
    end

    it "rejects attaching files to completed commissions" do
      commission.update!(status: Commission::STATUS_COMPLETED)
      file = fixture_file_upload("test.pdf")
      blob = ActiveStorage::Blob.create_and_upload!(io: file, filename: "test.pdf")

      expect do
        put :update, params: { id: commission.external_id, file_signed_ids: [blob.signed_id] }, as: :json
      end.to not_change { commission.reload.files.count }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to eq({ "errors" => ["This commission has already been completed, so its files can no longer be changed."] })
    end

    it "rejects purging files while the completion charge is still settling" do
      commission.files.attach(file_fixture("test.png"))
      commission.update!(
        completion_purchase: create(:purchase, link: commission.deposit_purchase.link, seller: commission.deposit_purchase.seller, is_commission_completion_purchase: true)
      )

      expect do
        put :update, params: { id: commission.external_id, file_signed_ids: [] }, as: :json
      end.to not_change { commission.reload.files.count }

      expect(commission.reload.status).to eq(Commission::STATUS_IN_PROGRESS)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to eq({ "errors" => ["This commission has already been completed, so its files can no longer be changed."] })
    end

    it "rejects purging files from completed commissions" do
      commission.files.attach(file_fixture("test.png"))
      commission.update!(status: Commission::STATUS_COMPLETED)

      expect do
        put :update, params: { id: commission.external_id, file_signed_ids: [] }, as: :json
      end.to not_change { commission.reload.files.count }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to eq({ "errors" => ["This commission has already been completed, so its files can no longer be changed."] })
      expect(commission.files.first.filename).to eq("test.png")
    end

    context "when commission is not found" do
      it "raises an ActiveRecord::RecordNotFound error" do
        expect do
          put :update, params: { id: "non_existent_id", file_signed_ids: [] }
        end.to raise_error(ActiveRecord::RecordNotFound)
      end
    end
  end

  describe "POST complete" do
    it_behaves_like "authorize called for action", :post, :complete do
      let(:policy_klass) { CommissionPolicy }
      let(:record) { commission }
      let(:request_params) { { id: commission.external_id } }
    end

    it "creates a completion purchase" do
      expect_any_instance_of(Commission).to receive(:create_completion_purchase!).and_call_original
      commission.files.attach(file_fixture("test.pdf"))

      post :complete, params: { id: commission.external_id }

      expect(response).to be_successful
      expect(response).to have_http_status(:no_content)

      commission.reload
      expect(commission.completion_purchase).to be_present
      expect(commission.status).to eq(Commission::STATUS_COMPLETED)
    end

    context "when an error occurs during completion" do
      it "returns an error message" do
        allow_any_instance_of(Commission).to receive(:create_completion_purchase!).and_raise(ActiveRecord::RecordInvalid.new)

        post :complete, params: { id: commission.external_id }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to eq({ "errors" => ["Failed to complete commission"] })
      end
    end

    context "when the completion charge fails on the buyer's card" do
      it "surfaces the underlying decline message instead of a generic error" do
        failed_purchase = Purchase.new
        failed_purchase.errors.add(:base, "Your card was declined.")
        allow_any_instance_of(Commission).to receive(:create_completion_purchase!)
          .and_raise(ActiveRecord::RecordInvalid.new(failed_purchase))

        post :complete, params: { id: commission.external_id }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to eq({ "errors" => ["Your card was declined."] })
      end
    end

    context "when an unexpected error occurs during completion" do
      it "returns the generic error message" do
        allow_any_instance_of(Commission).to receive(:create_completion_purchase!).and_raise(StandardError.new("boom"))

        post :complete, params: { id: commission.external_id }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to eq({ "errors" => ["Failed to complete commission"] })
      end
    end

    context "when commission is not found" do
      it "raises an ActiveRecord::RecordNotFound error" do
        expect do
          post :complete, params: { id: "non_existent_id" }
        end.to raise_error(ActiveRecord::RecordNotFound)
      end
    end
  end
end
