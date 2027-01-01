# frozen_string_literal: true

require "spec_helper"

describe Lulu::PrintJobService do
  let(:job) { create(:lulu_print_job) }
  let(:api) { instance_double(Lulu::Api, authenticate: nil) }
  let(:created) { { "id" => 4711, "external_id" => job.external_id, "status" => { "name" => "CREATED", "message" => "Saved." } } }

  before do
    %i[printed_editions lulu_printing].each { Feature.activate_user(_1, job.base_variant.owning_product.user) }
    allow(Lulu::Api).to receive(:new).and_return(api)
    allow_any_instance_of(described_class).to receive(:signed_download_url_for_s3_key_and_filename) { |_, key, *| "https://signed.example/#{key}" }
    allow(ErrorNotifier).to receive(:notify)
  end

  def perform(print_job = job) = described_class.new(print_job).perform

  def refund! = job.purchase.update!(stripe_refunded: true)

  describe "sending" do
    it "sends the copy with the files that passed, and saves Lulu's id" do
      job.update!(quantity: 2)
      expect(api).to receive(:create_print_job) do |**request|
        expect(LuluPrintJob.find(job.id).status).to eq("submitting")
        expect(request).to include(external_id: job.external_id, shipping_level: "MAIL", production_delay: 1440, contact_email: ApplicationMailer::SUPPORT_EMAIL)
        expect(request[:shipping_address]).to include(name: "Ada Reader", postcode: "78701")
        expect(request[:line_items]).to eq([{
                                             title: job.purchase.link.name,
                                             quantity: 2,
                                             printable_normalization: {
                                               pod_package_id: "0600X0900.BW.STD.PB.060UW444.MXX",
                                               interior: { source_url: "https://signed.example/attachments/seller/guid/original/pages.pdf", source_md5sum: "md5" },
                                               cover: { source_url: "https://signed.example/attachments/seller/guid/original/cover.pdf", source_md5sum: "md5" },
                                             },
                                           }])
        created
      end

      perform

      expect(job.reload).to have_attributes(lulu_id: "4711", status: "created", status_message: "Saved.")
      expect(job.submitted_at).to be_present
      perform
    end

    it "sends a copy once when two workers have it" do
      other = LuluPrintJob.find(job.id)
      expect(api).to receive(:create_print_job).once.and_return(created)
      allow(api).to receive(:authenticate) { perform(other) if other.pending? && !@nested && (@nested = true) }

      perform

      expect(job.reload.status).to eq("created")
    end

    it "waits while the switch is off" do
      Feature.deactivate_user(:lulu_printing, job.base_variant.owning_product.user)

      perform

      expect(job.reload).to be_pending
    end

    it "keeps the copy waiting when Lulu gives no token" do
      allow(api).to receive(:authenticate).and_raise(Lulu::Api::TemporaryError)

      expect { perform }.to raise_error(Lulu::Api::TemporaryError)
      expect(job.reload).to be_pending
    end

    it "keeps the copy waiting when Lulu refuses the token of the request" do
      allow(api).to receive(:create_print_job).and_raise(Lulu::Api::InvalidCredentials)

      expect { perform }.to raise_error(Lulu::Api::InvalidCredentials)
      expect(job.reload).to be_pending
    end

    it "tells the team when Lulu refuses the copy" do
      allow(api).to receive(:create_print_job).and_raise(Lulu::Api::InvalidRequest, "postcode: not valid")

      perform

      expect(job.reload).to have_attributes(status: "refused", status_message: "postcode: not valid")
      expect(ErrorNotifier).to have_received(:notify).with("A sold copy was not sent to Lulu", lulu_print_job_id: job.id, reason: "postcode: not valid")
    end

    it "sends nothing when a file is gone or the address does not fit" do
      allow_any_instance_of(described_class).to receive(:signed_download_url_for_s3_key_and_filename).and_raise(Aws::S3::Errors::NotFound.new(nil, ""))
      perform
      expect(job.reload).to have_attributes(status: "refused", status_message: Lulu::CheckEditionService::FILE_NOT_FOUND)

      job.update!(status: "pending")
      job.purchase.update!(street_address: "a" * 40)
      perform
      expect(job.reload).to have_attributes(status: "refused", status_message: described_class::ADDRESS_CHANGED)
    end
  end

  describe "a request without a clear answer" do
    before do
      allow(api).to receive(:create_print_job).and_raise(Lulu::Api::TemporaryError)
      expect { perform }.to raise_error(Lulu::Api::TemporaryError)
    end

    it "is not sent again before Lulu's list can show it" do
      travel_to(29.minutes.from_now) { perform }

      expect(job.reload.status).to eq("submitting")
      expect(api).to have_received(:create_print_job).once
    end

    it "takes the job that Lulu made" do
      allow(api).to receive(:print_jobs).with(search: job.external_id).and_return("results" => [created.merge("id" => 9, "external_id" => "other"), created])

      travel_to(31.minutes.from_now) { perform }

      expect(job.reload).to have_attributes(status: "created", lulu_id: "4711")
      expect(api).to have_received(:create_print_job).once
    end

    it "tells the team when Lulu made two" do
      allow(api).to receive(:print_jobs).and_return("results" => [created.merge("id" => 4712), created])

      travel_to(31.minutes.from_now) { perform }

      expect(job.reload.lulu_id).to eq("4711")
      expect(ErrorNotifier).to have_received(:notify).with("Lulu has several print jobs for one sale", lulu_print_job_id: job.id, lulu_ids: [4712, 4711])
    end

    it "is sent again when Lulu does not have it" do
      allow(api).to receive(:print_jobs).and_return("results" => [])
      allow(api).to receive(:create_print_job).and_return(created)

      travel_to(31.minutes.from_now) { perform }

      expect(job.reload.status).to eq("created")
    end

    it "is found and cancelled when the sale was refunded in the meantime" do
      refund!
      allow(api).to receive(:print_jobs).and_return("results" => [created])
      allow(api).to receive(:cancel_print_job).with("4711").and_return("name" => "CANCELED")

      travel_to(31.minutes.from_now) { perform }

      expect(job.reload.status).to eq("canceled")
    end
  end

  describe "a refunded sale" do
    it "is never sent" do
      refund!

      perform

      expect(job.reload.status).to eq("canceled")
    end

    it "is cancelled at Lulu, also with the switch off" do
      Feature.deactivate_user(:lulu_printing, job.base_variant.owning_product.user)
      job.update!(lulu_id: "4711", status: "unpaid")
      refund!
      expect(api).to receive(:cancel_print_job).with("4711").once.and_return("name" => "CANCELED")

      2.times { perform }

      expect(job.reload.status).to eq("canceled")
    end

    it "is cancelled when the refund came during the request" do
      allow(api).to receive(:create_print_job) do
        Purchase.find(job.purchase_id).update!(stripe_refunded: true)
        created
      end
      allow(api).to receive(:cancel_print_job).and_return("name" => "CANCELED")

      perform

      expect(job.reload.status).to eq("canceled")
    end

    it "is cancelled after a dispute, until the dispute is won" do
      job.update!(lulu_id: "4711", status: "unpaid")
      job.purchase.update!(chargeback_date: Time.current, chargeback_reversed: true)
      perform
      expect(job.reload.status).to eq("unpaid")

      job.purchase.update!(chargeback_reversed: false)
      allow(api).to receive(:cancel_print_job).and_return("name" => "CANCELED")
      perform
      expect(job.reload.status).to eq("canceled")
    end

    it "tries to cancel until Lulu prints the copy, and then tells the team once" do
      job.update!(lulu_id: "4711", status: "unpaid")
      refund!
      allow(api).to receive(:cancel_print_job).and_raise(Lulu::Api::InvalidRequest)
      allow(api).to receive(:print_job).with("4711").and_return(
        created.merge("status" => { "name" => "PRODUCTION_DELAYED", "message" => nil }),
        created.merge("status" => { "name" => "IN_PRODUCTION", "message" => nil }),
      )

      perform
      expect(job.reload.status).to eq("production_delayed")
      expect(ErrorNotifier).not_to have_received(:notify)

      2.times { perform }
      expect(job.reload.status).to eq("in_production")
      expect(ErrorNotifier).to have_received(:notify).once.with("Lulu did not cancel a refunded print job", lulu_print_job_id: job.id, status: "in_production")
    end
  end
end
