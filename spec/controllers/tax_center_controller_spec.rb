# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe TaxCenterController, type: :controller, inertia: true do
  let(:seller) { create(:user, created_at: 2.years.ago) }

  before do
    create(:user_compliance_info, user: seller)
  end

  describe "GET index" do
    include_context "with user signed in as admin for seller"

    it_behaves_like "authorize called for action", :get, :index do
      let(:record) { :balance }
    end

    it "renders successfully" do
      travel_to Time.new(2024, 6, 15) do
        create(:user_tax_form, user: seller, tax_year: 2024, tax_form_type: "us_1099_k")

        get :index

        expect(response).to be_successful
        expect(inertia.component).to eq("TaxCenter/Index")
        expect(inertia.props).to include(TaxCenterPresenter.new(seller:, year: 2024).props)
        expect(controller.send(:page_title)).to eq("Payouts")
      end
    end

    it "uses the provided year parameter" do
      create(:user_tax_form, user: seller, tax_year: 2023, tax_form_type: "us_1099_k")

      get :index, params: { year: 2023 }

      expect(response).to be_successful
      expect(inertia.props).to include(TaxCenterPresenter.new(seller:, year: 2023).props)
    end

    context "when seller is not from the US" do
      before do
        seller.alive_user_compliance_info.mark_deleted!
        create(:user_compliance_info_singapore, user: seller)
      end

      it "redirects to dashboard with alert" do
        get :index

        expect(response).to redirect_to(dashboard_path)
        expect(flash[:alert]).to eq("Tax center is not enabled for your account.")
      end
    end

    context "when seller is suspended for TOS violation" do
      let(:admin_user) { create(:user) }
      let!(:product) { create(:product, user: seller) }

      before do
        seller.flag_for_tos_violation(author_id: admin_user.id, product_id: product.id)
        seller.suspend_for_tos_violation(author_id: admin_user.id)
        sign_in seller
        cookies.encrypted[:current_seller_id] = seller.id
        # NOTE: The invalidate_active_sessions! callback from suspending the user, interferes
        # with the login mechanism, this is a hack get the `sign_in user` method work correctly
        request.env["warden"].session["last_sign_in_at"] = DateTime.current.to_i
      end

      it "renders successfully" do
        get :index

        expect(response).to be_successful
        expect(inertia.component).to eq("TaxCenter/Index")
      end
    end
  end

  describe "GET download" do
    include_context "with user signed in as admin for seller"

    let(:year) { 2024 }
    let(:form_type) { "us_1099_k" }
    let(:stripe_account_id) { "acct_1234567890" }

    before do
      create(:user_tax_form, user: seller, tax_year: year, tax_form_type: form_type)
      create(:merchant_account, user: seller, charge_processor_merchant_id: stripe_account_id)
    end

    it_behaves_like "authorize called for action", :get, :download do
      let(:record) { :balance }
      let(:policy_method) { :index? }
      let(:request_params) { { year:, form_type: } }
    end

    it "sends the tax form PDF file" do
      pdf_tempfile = Tempfile.new(["tax_form", ".pdf"])
      pdf_tempfile.write("PDF content")
      pdf_tempfile.rewind

      allow_any_instance_of(StripeTaxFormsApi).to receive(:download_tax_form).and_return(pdf_tempfile)

      get :download, params: { year:, form_type: }

      expect(response).to be_successful
      expect(response.headers["Content-Type"]).to eq("application/pdf")
      expect(response.headers["Content-Disposition"]).to include("attachment")
      expect(response.headers["Content-Disposition"]).to include("1099-K-2024.pdf")

      pdf_tempfile.close
      pdf_tempfile.unlink
    end

    it "sends the file when Ruby frees memory before the download starts" do
      allow_any_instance_of(StripeTaxFormsApi).to receive(:download_tax_form) do
        Tempfile.new(["tax_form", ".pdf"]).tap { _1.write("PDF content") }
      end

      get :download, params: { year:, form_type: }
      GC.start

      expect(response.body).to eq("PDF content")
    end

    context "when tax form does not exist" do
      it "redirects with error message" do
        get :download, params: { year: 2020, form_type: }

        expect(response).to redirect_to(tax_center_path(year: 2020))
        expect(flash[:alert]).to eq("Tax form not available for download.")
      end
    end

    context "when tax form has stripe_account_id stored" do
      it "uses the stored stripe_account_id if it belongs to the seller" do
        tax_form = UserTaxForm.last
        tax_form.stripe_account_id = stripe_account_id
        tax_form.save!

        pdf_tempfile = Tempfile.new(["tax_form", ".pdf"])
        pdf_tempfile.write("PDF content")
        pdf_tempfile.rewind

        allow_any_instance_of(StripeTaxFormsApi).to receive(:download_tax_form).and_return(pdf_tempfile)

        get :download, params: { year:, form_type: }

        expect(response).to be_successful

        pdf_tempfile.close
        pdf_tempfile.unlink
      end
    end

    context "when tax form was filed with a different Stripe account" do
      let(:old_stripe_account_id) { "acct_old_account" }

      before do
        create(:merchant_account, user: seller, charge_processor_merchant_id: old_stripe_account_id)

        tax_form = UserTaxForm.last
        tax_form.stripe_account_id = old_stripe_account_id
        tax_form.save!
      end

      it "uses the old Stripe account stored in the tax form" do
        pdf_tempfile = Tempfile.new(["tax_form", ".pdf"])
        pdf_tempfile.write("PDF content")
        pdf_tempfile.rewind

        allow_any_instance_of(StripeTaxFormsApi).to receive(:download_tax_form).and_return(pdf_tempfile)

        get :download, params: { year:, form_type: }

        expect(response).to be_successful

        pdf_tempfile.close
        pdf_tempfile.unlink
      end
    end

    context "when stored stripe_account_id does not belong to seller" do
      before do
        tax_form = UserTaxForm.last
        tax_form.stripe_account_id = "acct_someone_else"
        tax_form.save
      end

      it "redirects with error message" do
        get :download, params: { year:, form_type: }

        expect(response).to redirect_to(tax_center_path(year:))
        expect(flash[:alert]).to eq("Tax form not available for download.")
      end
    end

    context "when download fails from Stripe API" do
      before do
        allow_any_instance_of(StripeTaxFormsApi).to receive(:download_tax_form).and_return(nil)
      end

      it "redirects to the S3 download url if it is present" do
        allow_any_instance_of(User).to receive(:tax_form_1099_download_url).and_return("https://example.com/tax1099k.pdf")

        get :download, params: { year:, form_type: }

        expect(response).to redirect_to("https://example.com/tax1099k.pdf")
        expect(flash[:alert]).to be nil
      end

      it "redirects with error message" do
        get :download, params: { year:, form_type: }

        expect(response).to redirect_to(tax_center_path(year:))
        expect(flash[:alert]).to eq("Tax form not available for download.")
      end
    end

    context "when seller is not from the US" do
      before do
        seller.alive_user_compliance_info.mark_deleted!
        create(:user_compliance_info_singapore, user: seller)
      end

      it "redirects to dashboard with alert" do
        get :download, params: { year:, form_type: }

        expect(response).to redirect_to(dashboard_path)
        expect(flash[:alert]).to eq("Tax center is not enabled for your account.")
      end
    end

    context "when seller is suspended for TOS violation" do
      let(:admin_user) { create(:user) }
      let!(:product) { create(:product, user: seller) }

      before do
        seller.flag_for_tos_violation(author_id: admin_user.id, product_id: product.id)
        seller.suspend_for_tos_violation(author_id: admin_user.id)
        sign_in seller
        cookies.encrypted[:current_seller_id] = seller.id
        # NOTE: The invalidate_active_sessions! callback from suspending the user, interferes
        # with the login mechanism, this is a hack get the `sign_in user` method work correctly
        request.env["warden"].session["last_sign_in_at"] = DateTime.current.to_i
      end

      it "sends the tax form PDF file" do
        pdf_tempfile = Tempfile.new(["tax_form", ".pdf"])
        pdf_tempfile.write("PDF content")
        pdf_tempfile.rewind

        allow_any_instance_of(StripeTaxFormsApi).to receive(:download_tax_form).and_return(pdf_tempfile)

        get :download, params: { year:, form_type: }

        expect(response).to be_successful

        pdf_tempfile.close
        pdf_tempfile.unlink
      end
    end
  end

  describe "POST request_transaction_report" do
    include_context "with user signed in as admin for seller"

    let(:year) { 2024 }
    let(:stripe_account_id) { "acct_1234567890" }

    before do
      create(:user_tax_form, user: seller, tax_year: year, tax_form_type: "us_1099_k")
      create(:merchant_account, user: seller, charge_processor_merchant_id: stripe_account_id)
    end

    it_behaves_like "authorize called for action", :post, :request_transaction_report do
      let(:record) { :balance }
      let(:policy_method) { :index? }
      let(:request_params) { { year: } }
    end

    it "enqueues the report worker and responds with success" do
      post :request_transaction_report, params: { year: }

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to be(true)
      expect(TaxFormTransactionReportJob).to have_enqueued_sidekiq_job(seller.id, year)
    end

    context "when no 1099-K exists for the year" do
      it "responds with not found and does not enqueue the worker" do
        post :request_transaction_report, params: { year: 2020 }

        expect(response).to have_http_status(:not_found)
        expect(TaxFormTransactionReportJob.jobs).to be_empty
      end
    end

    context "when the stored stripe_account_id does not belong to the seller" do
      before do
        tax_form = UserTaxForm.last
        tax_form.stripe_account_id = "acct_someone_else"
        tax_form.save!
      end

      it "responds with not found and does not enqueue the worker" do
        post :request_transaction_report, params: { year: }

        expect(response).to have_http_status(:not_found)
        expect(TaxFormTransactionReportJob.jobs).to be_empty
      end
    end

    context "when seller is not from the US" do
      before do
        seller.alive_user_compliance_info.mark_deleted!
        create(:user_compliance_info_singapore, user: seller)
      end

      it "redirects to dashboard with alert" do
        post :request_transaction_report, params: { year: }

        expect(response).to redirect_to(dashboard_path)
        expect(flash[:alert]).to eq("Tax center is not enabled for your account.")
      end
    end
  end
end
