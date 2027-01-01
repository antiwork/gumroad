# frozen_string_literal: true

# Takes one print job a step further: sends it to Lulu once, or cancels it when its sale was refunded.
# Lulu makes a second book for a second request, so a request without a clear answer is never sent again before a search.
class Lulu::PrintJobService
  include SignedUrlHelper

  # Lulu's list can miss a job for a while after Lulu made it.
  SEARCH_AFTER = 30.minutes
  MAX_TITLE_LENGTH = 255
  ADDRESS_CHANGED = "The buyer's address does not fit Lulu's limits."

  def initialize(job)
    @job = job
  end

  def perform
    find_lost_job if job.submitting? && job.submitted_at < SEARCH_AFTER.ago
    submit if job.pending?
    cancel_at_lulu if job.cancelable_at_lulu? && sale_undone?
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

    # After a refusal the next run tries again, as long as Lulu can still cancel the job.
    def cancel_at_lulu
      answer = api.cancel_print_job(job.lulu_id)
      job.update!(status: answer.fetch("name").downcase, status_message: answer["message"])
    rescue Lulu::Api::InvalidRequest
      save_answer(api.print_job(job.lulu_id))
      return if job.cancelable_at_lulu? || job.status == LuluPrintJob::CANCELED

      ErrorNotifier.notify("Lulu did not cancel a refunded print job", lulu_print_job_id: job.id, status: job.status)
    end

    def refuse(reason)
      ErrorNotifier.notify("A sold copy was not sent to Lulu", lulu_print_job_id: job.id, reason:) if change(status: LuluPrintJob::REFUSED, status_message: reason)
      nil
    end

    def save_answer(answer)
      job.update!(lulu_id: answer.fetch("id"), status: answer.fetch("status").fetch("name").downcase, status_message: answer["status"]["message"])
    end

    # Read again each time, because a refund can come during a request.
    def sale_undone? = job.purchase.reload.chargedback_not_reversed_or_refunded?

    def product = job.base_variant.owning_product

    def api = @_api ||= Lulu::Api.new
end
