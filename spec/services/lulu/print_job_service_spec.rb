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
    stub_const("GUMROAD_ADMIN_ID", create(:admin_user).id)
  end

  def perform(print_job = job) = described_class.new(print_job).perform

  def refund! = job.purchase.update!(stripe_refunded: true)

  def lulu_says(name, **line_item)
    allow(api).to receive(:print_job) { |id| created.merge("id" => id, "status" => { "name" => name, "message" => "Changed." }, "line_items" => [line_item.stringify_keys]) }
  end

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

      lulu_says("UNPAID")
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

    it "tells the team and the seller when Lulu refuses the copy" do
      allow(api).to receive(:create_print_job).and_raise(Lulu::Api::InvalidRequest, "postcode: not valid")

      expect { perform }.to have_enqueued_mail(ContactingCreatorMailer, :printed_copy_missing).with(job.id)

      expect(job.reload).to have_attributes(status: "refused", status_message: "postcode: not valid")
      expect(ErrorNotifier).to have_received(:notify).with("A sold copy will not be printed", lulu_print_job_id: job.id, reason: "postcode: not valid")
    end

    it "keeps the job in the scheduled sweep until the seller email is queued" do
      job.purchase.update!(street_address: "a" * 40)
      delivery = ContactingCreatorMailer.printed_copy_missing(job.id)
      allow(ContactingCreatorMailer).to receive(:printed_copy_missing).and_return(delivery)
      allow(delivery).to receive(:deliver_later).and_return(false)

      expect { perform }.to raise_error(ActiveJob::EnqueueError)
      expect(job.reload.status).to eq("pending")
      allow(delivery).to receive(:deliver_later).and_call_original
      expect { 2.times { perform } }.to have_enqueued_mail(ContactingCreatorMailer, :printed_copy_missing).once.with(job.id)
    end

    it "sends nothing when a file is gone or the address does not fit, and tells the team each time" do
      allow_any_instance_of(described_class).to receive(:signed_download_url_for_s3_key_and_filename).and_raise(Aws::S3::Errors::NotFound.new(nil, ""))
      perform
      expect(job.reload).to have_attributes(status: "refused", status_message: Lulu::CheckEditionService::FILE_NOT_FOUND)

      job.update!(status: "pending")
      job.purchase.update!(street_address: "a" * 40)
      perform
      expect(job.reload).to have_attributes(status: "refused", status_message: described_class::ADDRESS_CHANGED)
      expect(ErrorNotifier).to have_received(:notify).twice.with("A sold copy will not be printed", hash_including(lulu_print_job_id: job.id))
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

  describe "the state at Lulu" do
    let(:tracking_url) { "https://tools.usps.com/go/TrackConfirmAction?qtc_tLabels1=9400100000000000000000" }

    before { job.update!(lulu_id: "4711", status: "unpaid", submitted_at: 1.hour.ago) }

    it "is saved until the job has ended" do
      lulu_says("PRODUCTION_READY")
      travel_to(1.hour.from_now) { expect { perform }.to change { job.reload.updated_at } }
      expect(job).to have_attributes(status: "production_ready", status_message: "Changed.")

      lulu_says("DELIVERED")
      2.times { perform }

      expect(job.reload.status).to eq("delivered")
      expect(api).to have_received(:print_job).twice
    end

    it "retries a shipment email when the queue refused it" do
      lulu_says("SHIPPED", tracking_urls: [tracking_url])
      delivery = CustomerLowPriorityMailer.printed_copy_shipped(job.id)
      allow(CustomerLowPriorityMailer).to receive(:printed_copy_shipped).and_return(delivery)
      allow(delivery).to receive(:deliver_later).and_raise(ActiveJob::EnqueueError)

      expect { perform }.to raise_error(ActiveJob::EnqueueError)
      allow(delivery).to receive(:deliver_later).and_call_original
      expect { perform }.to have_enqueued_mail(CustomerLowPriorityMailer, :printed_copy_shipped).once.with(job.id)
    end

    it "tells the buyer once that a copy was shipped, and marks the sale as shipped" do
      lulu_says("SHIPPED", tracking_urls: [tracking_url])

      expect { perform }.to have_enqueued_mail(CustomerLowPriorityMailer, :printed_copy_shipped).once.with(job.id)
      expect(job.reload).to have_attributes(status: "shipped", tracking_url:)
      expect(job.purchase.reload.shipment).to have_attributes(ship_state: "shipped", shipped_at: be_present, tracking_url:)

      job.update!(status: "in_production")
      expect { perform }.not_to have_enqueued_mail(CustomerLowPriorityMailer, :printed_copy_shipped)
    end

    it "uses the shipment that another worker saved after this worker loaded the purchase" do
      expect(job.purchase.shipment).to be_nil
      other_worker = Purchase.find(job.purchase_id)
      create(:shipment, purchase: other_worker, tracking_url: "https://seller.example/parcel")
      lulu_says("SHIPPED", tracking_urls: [tracking_url])

      expect { perform }.not_to change(Shipment, :count)
      expect(job.purchase.reload.shipment).to have_attributes(ship_state: "shipped", tracking_url: "https://seller.example/parcel")
    end

    it "leaves a bundle to the seller to mark as shipped when the seller sends one of its books" do
      other_book = create(:variant)
      job.purchase.update!(printed_bundle_variant_ids: [job.base_variant_id, other_book.id])
      lulu_says("SHIPPED", tracking_urls: [tracking_url])

      expect { perform }.to have_enqueued_mail(CustomerLowPriorityMailer, :printed_copy_shipped).once.with(job.id)
      expect(job.purchase.reload.shipment).to be_nil

      other_job = create(:lulu_print_job, purchase: job.purchase, base_variant: other_book, status: "refused")
      job.update!(status: "in_production")
      perform
      expect(job.purchase.reload.shipment).to be_nil

      other_job.try_again!
      job.update!(status: "in_production")
      perform
      expect(job.purchase.reload.shipment).to be_shipped
    end

    it "keeps the tracking link of the seller, and leaves out a link that is missing or not safe" do
      shipment = create(:shipment, purchase: job.purchase, tracking_url: "https://seller.example/parcel")
      [nil, [], ["javascript:alert(1)"]].each do |tracking_urls|
        job.update!(status: "in_production")
        lulu_says("SHIPPED", tracking_urls:)
        perform
      end

      expect(job.reload).to have_attributes(status: "shipped", tracking_url: nil)
      expect(shipment.reload).to have_attributes(ship_state: "shipped", tracking_url: "https://seller.example/parcel")
    end

    it "sends a rejected copy once more, and then tells the team and the seller" do
      lulu_says("REJECTED")

      expect { perform }.not_to have_enqueued_mail(ContactingCreatorMailer, :printed_copy_missing)
      expect(job.reload.status).to eq("rejected")
      second = job.purchase.lulu_print_jobs.last
      expect(second).to have_attributes(attempt: 2, status: "pending", lulu_id: nil, **job.slice(:base_variant_id, :quantity, :interior_url, :cover_md5, :quoted_cost_cents))
      expect(second.external_id).not_to eq(job.external_id)

      second.update!(lulu_id: "4712", status: "unpaid", submitted_at: Time.current)
      expect { perform(second) }.to have_enqueued_mail(ContactingCreatorMailer, :printed_copy_missing).once.with(second.id)
      expect(ErrorNotifier).to have_received(:notify).once.with("A sold copy will not be printed", lulu_print_job_id: second.id, reason: "Lulu answered with rejected.")
      expect(job.purchase.lulu_print_jobs.count).to eq(2)
    end

    it "tells the team and the seller when Lulu cancels a copy that is still sold" do
      lulu_says("CANCELED")

      expect { perform }.to have_enqueued_mail(ContactingCreatorMailer, :printed_copy_missing).with(job.id)
      expect(job.purchase.lulu_print_jobs.count).to eq(1)
    end

    it "sends the mail about a missing copy after the seller got the cost back" do
      lulu_says("CANCELED")
      now = Time.current

      expect { perform }.to have_enqueued_mail(ContactingCreatorMailer, :printed_copy_missing).with(job.id).at(a_value > now + 2.seconds)
      expect(ContactingCreatorMailer.printed_copy_missing(job.id).body.encoded).to include("back into your Gumroad balance")
    end

    it "does nothing more for a refunded sale" do
      refund!
      %w[REJECTED CANCELED].each do |name|
        job.update!(status: "production_ready")
        lulu_says(name)
        expect { perform }.not_to have_enqueued_mail(ContactingCreatorMailer, :printed_copy_missing)
      end

      expect(job.purchase.lulu_print_jobs.count).to eq(1)
      expect(ErrorNotifier).not_to have_received(:notify)
    end

    it "tells the team each time when Lulu has an error, and reads the job again" do
      lulu_says("ERROR")
      2.times { perform }
      expect(ErrorNotifier).to have_received(:notify).twice.with("A sold copy is stuck at Lulu", lulu_print_job_id: job.id, status: "error")

      lulu_says("SHIPPED")
      perform
      expect(job.reload.status).to eq("shipped")
    end

    it "tells the team when a copy stays unpaid" do
      lulu_says("UNPAID")
      travel_to(2.days.from_now) { perform }
      expect(ErrorNotifier).not_to have_received(:notify)

      travel_to(3.days.from_now) { perform }
      expect(ErrorNotifier).to have_received(:notify).once.with("A sold copy is stuck at Lulu", lulu_print_job_id: job.id, status: "unpaid")
    end

    it "does not cancel a copy when another worker has already seen it in production" do
      refund!
      allow(api).to receive(:print_job) do
        LuluPrintJob.find(job.id).update!(status: "in_production")
        created.merge("status" => { "name" => "UNPAID" })
      end

      expect(api).not_to receive(:cancel_print_job)
      perform

      expect(job.reload.status).to eq("in_production")
    end

    it "keeps the end that another worker saved" do
      allow(api).to receive(:print_job) do
        LuluPrintJob.find(job.id).update!(status: "shipped")
        created.merge("status" => { "name" => "IN_PRODUCTION", "message" => nil })
      end

      perform

      expect(job.reload.status).to eq("shipped")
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
      job.update!(lulu_id: "4711", status: "created", submitted_at: Time.current)
      lulu_says("UNPAID")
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
      lulu_says("PRODUCTION_DELAYED")
      job.purchase.update!(chargeback_date: Time.current, chargeback_reversed: true)
      perform
      expect(job.reload.status).to eq("production_delayed")

      job.purchase.update!(chargeback_reversed: false)
      allow(api).to receive(:cancel_print_job).and_return("name" => "CANCELED")
      perform
      expect(job.reload.status).to eq("canceled")
    end

    it "gives the seller Lulu's cost back, and after a dispute only when it is won" do
      seller = job.purchase.seller
      job.update!(lulu_id: "4711", status: "unpaid", submitted_at: Time.current)
      job.purchase.update!(chargeback_date: Time.current)
      lulu_says("UNPAID")
      allow(api).to receive(:cancel_print_job).and_return("name" => "CANCELED")
      perform
      expect(job.reload).to have_attributes(status: "canceled", returned_cost_cents: 0)

      job.purchase.update!(chargeback_reversed: true)
      2.times { perform }
      expect(seller.reload.unpaid_balance_cents).to eq(14_84)
    end

    it "reports a refunded copy even if the next status is shipped" do
      job.update!(lulu_id: "4711", status: "production_delayed", submitted_at: Time.current)
      refund!
      lulu_says("SHIPPED")

      2.times { perform }

      expect(ErrorNotifier).to have_received(:notify).once.with("Lulu prints a refunded copy", lulu_print_job_id: job.id, status: "shipped")
    end

    it "tells the team once when the refund comes after printing starts" do
      job.update!(lulu_id: "4711", status: "in_production", submitted_at: Time.current)
      refund!
      lulu_says("IN_PRODUCTION")

      2.times { perform }

      expect(ErrorNotifier).to have_received(:notify).once.with("Lulu prints a refunded copy", lulu_print_job_id: job.id, status: "in_production")
    end

    it "tries to cancel until Lulu prints the copy, and then tells the team once" do
      job.update!(lulu_id: "4711", status: "unpaid", submitted_at: Time.current)
      refund!
      allow(api).to receive(:cancel_print_job).and_raise(Lulu::Api::InvalidRequest)
      lulu_says("PRODUCTION_DELAYED")
      2.times { perform }
      expect(ErrorNotifier).not_to have_received(:notify)

      lulu_says("IN_PRODUCTION")
      2.times { perform }
      expect(job.reload.status).to eq("in_production")
      expect(api).to have_received(:cancel_print_job).twice
      expect(ErrorNotifier).to have_received(:notify).once.with("Lulu prints a refunded copy", lulu_print_job_id: job.id, status: "in_production")
    end
  end
end
