# frozen_string_literal: true

# Takes one print job a step further: sends it to Lulu once, reads its status, or cancels it when its sale was refunded.
# Lulu makes a second book for a second request, so a request without a clear answer is never sent again before a search.
class Lulu::PrintJobService
  include SignedUrlHelper

  # Lulu's list can miss a job for a while after Lulu made it.
  SEARCH_AFTER = 30.minutes
  # Lulu charges our card after the production delay, so a job that is unpaid for longer means that it could not.
  UNPAID_LIMIT = LuluPrintJob::PRODUCTION_DELAY * 3
  MAX_TITLE_LENGTH = 255
  ADDRESS_CHANGED = "The buyer's address does not fit Lulu's limits."

  def initialize(job)
    @job = job
  end

  def perform
    save_answer(api.print_job(job.lulu_id)) if job.underway?
    find_lost_job if job.submitting? && job.submitted_at < SEARCH_AFTER.ago
    submit if job.pending?
    cancel_at_lulu if job.cancelable_at_lulu? && sale_undone?
    # A dispute can come after the copy was canceled.
    job.settle_cost!
  end

  private
    attr_reader :job

    def submit
      return change(status: LuluPrintJob::CANCELED) if sale_undone?
      return unless Lulu.enabled_for?(product)

      # A problem with the token or the files must show before the job is marked as sent.
      api.authenticate
      request = build_request
      send_to_lulu(request) if request && change(status: LuluPrintJob::SUBMITTING, submitted_at: Time.current)
    end

    # An error that is not caught here leaves the job as "submitting", because Lulu may have it.
    def send_to_lulu(request)
      save_answer(api.create_print_job(**request))
    rescue Lulu::Api::InvalidRequest => e
      refuse(e.message)
    rescue Lulu::Api::InvalidCredentials
      # Lulu made no job, so the next run can send it.
      change(status: LuluPrintJob::PENDING)
      raise
    end

    def build_request
      address = Lulu::Address.new(job.purchase)
      return refuse(ADDRESS_CHANGED) if address.error

      {
        external_id: job.external_id,
        contact_email: ApplicationMailer::SUPPORT_EMAIL,
        production_delay: LuluPrintJob::PRODUCTION_DELAY.in_minutes.to_i,
        shipping_level: job.shipping_level,
        shipping_address: address.to_h,
        line_items: [{
          title: product.name.truncate(MAX_TITLE_LENGTH),
          quantity: job.quantity,
          printable_normalization: {
            pod_package_id: job.pod_package_id,
            interior: source_file(job.interior_url, job.interior_md5),
            cover: source_file(job.cover_url, job.cover_md5),
          },
        }],
      }
    rescue Aws::S3::Errors::NotFound, Aws::S3::Errors::NoSuchKey
      refuse(Lulu::CheckEditionService::FILE_NOT_FOUND)
    end

    # The MD5 is of the file that passed Lulu's check. Lulu rejects any other file, and ignores a key that it does not know.
    def source_file(url, md5)
      key = url.delete_prefix(S3_BASE_URL)
      { source_url: signed_download_url_for_s3_key_and_filename(key, File.basename(key), expires_in: SIGNED_S3_URL_VALID_FOR_MAXIMUM), source_md5sum: md5 }
    end

    # Several workers can have the same job. Only the first one that saves goes on, and the others get false.
    def change(**attributes)
      seen = job.values_at(:status, :submitted_at)
      job.with_lock { job.values_at(:status, :submitted_at) == seen && job.update!(attributes) }
    end

    def find_lost_job
      found = api.print_jobs(search: job.external_id).fetch("results").select { _1["external_id"] == job.external_id }
      ErrorNotifier.notify("Lulu has several print jobs for one sale", lulu_print_job_id: job.id, lulu_ids: found.pluck("id")) if found.many?
      return save_answer(found.last) if found.any?

      change(status: LuluPrintJob::PENDING)
    end

    def cancel_at_lulu
      answer = api.cancel_print_job(job.lulu_id)
      job.update!(status: answer.fetch("name").downcase, status_message: answer["message"])
    rescue Lulu::Api::InvalidRequest
      # The next run reads the status, and tries again as long as Lulu can still cancel the job.
    end

    def refuse(reason)
      # A refused job leaves the scheduled sweep, so keep it eligible until the email is queued.
      LuluPrintJob.transaction(requires_new: true) do
        report_missing_copy(reason) if change(status: LuluPrintJob::REFUSED, status_message: reason)
      end
      nil
    end

    # The status is saved last and every step before it can run twice, so the next run finishes one that stopped halfway.
    def save_answer(answer)
      seen = job.values_at(:status, :submitted_at)
      status = answer.fetch("status").fetch("name").downcase
      case status
      when *LuluPrintJob::SHIPPED
        report_refunded_copy(status) if sale_undone?
        announce_parcel(answer.dig("line_items", 0, "tracking_urls", 0))
      when LuluPrintJob::REJECTED, LuluPrintJob::CANCELED then replace_missing_copy(status) unless sale_undone?
      when *LuluPrintJob::PRINTING then report_refunded_copy(status) if sale_undone?
      when LuluPrintJob::ERROR then report_stuck_job(status)
      when LuluPrintJob::UNPAID then report_stuck_job(status) if job.submitted_at < UNPAID_LIMIT.ago
      end

      job.with_lock do
        # Another worker can have a newer answer.
        next if job.status.in?(LuluPrintJob::ENDED) || job.values_at(:status, :submitted_at) != seen

        job.update!(lulu_id: answer.fetch("id"), status:, status_message: answer["status"]["message"], updated_at: Time.current)
      end
    end

    # A bundle can have more parcels, so the buyer gets a mail for each one.
    def announce_parcel(tracking_url)
      job.update!(tracking_url:) if Shipment.display_safe_tracking_link(tracking_url)
      mark_sale_as_shipped unless seller_has_copies_to_send?
      deliver_once(CustomerLowPriorityMailer, :printed_copy_shipped, queue: "low")
    end

    def mark_sale_as_shipped
      purchase = job.purchase
      purchase.with_lock do
        shipment = purchase.shipment || purchase.build_shipment
        shipment.update!(ship_state: "shipped", shipped_at: shipment.shipped_at || Time.current, tracking_url: shipment.tracking_url.presence || job.tracking_url)
      end
    end

    # The seller sends the books of a bundle that do not come from Lulu, and then marks the sale as shipped.
    def seller_has_copies_to_send?
      from_lulu = job.purchase.lulu_print_jobs.where.not(status: LuluPrintJob::NOT_PRINTED).pluck(:base_variant_id)
      (job.purchase.printed_bundle_variant_ids.to_a - from_lulu).any?
    end

    # Lulu rejects a job before it charges for it, for example when it could not get a file. A new job has new links to the files.
    def replace_missing_copy(status)
      return job.try_again! if status == LuluPrintJob::REJECTED && job.attempt < LuluPrintJob::MAX_ATTEMPTS

      report_missing_copy("Lulu answered with #{status}.")
    end

    def report_missing_copy(reason)
      ErrorNotifier.notify("A sold copy will not be printed", lulu_print_job_id: job.id, reason:)
      deliver_once(ContactingCreatorMailer, :printed_copy_missing, queue: "default")
    end

    # Roll back the claim when the queue refuses the message so that the next run can send it.
    # The mail waits, because it says what is saved after this: the status, and the cost that the seller got back.
    def deliver_once(mailer, action, queue:)
      SentEmailInfo.transaction(requires_new: true) do
        SentEmailInfo.ensure_mailer_uniqueness(mailer.name, action.to_s, job.id) do
          raise ActiveJob::EnqueueError unless mailer.public_send(action, job.id).deliver_later(queue:, wait: 3.seconds)
        end
      end
    end

    def report_refunded_copy(status)
      SentEmailInfo.ensure_mailer_uniqueness("ErrorNotifier", "lulu_prints_refunded_copy", job.id) do
        ErrorNotifier.notify("Lulu prints a refunded copy", lulu_print_job_id: job.id, status:)
      end
    end

    def report_stuck_job(status)
      ErrorNotifier.notify("A sold copy is stuck at Lulu", lulu_print_job_id: job.id, status:)
    end

    # Read again each time, because a refund can come during a request.
    def sale_undone? = job.purchase.reload.chargedback_not_reversed_or_refunded?

    def product = job.base_variant.owning_product

    def api = @_api ||= Lulu::Api.new
end
