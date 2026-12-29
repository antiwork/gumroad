# frozen_string_literal: true

# Has Lulu check the files of an edition, one step for each call, because Lulu needs seconds for each file.
class Lulu::CheckEditionService
  include SignedUrlHelper

  MAX_FILE_SIZE = 1.gigabyte
  FILE_TOO_LARGE = "This file is larger than 1 GB. Upload a smaller one."
  FILE_NOT_FOUND = "We could not open this file. Upload it again."
  FORMAT_REFUSED = "Lulu can't print this book with these choices. Choose another binding, ink or page size."
  # Lulu's own message for this shows our signed URL.
  FETCH_FAILURE = /\AFailed to fetch/

  # `revision` is what the edition was when the check began. After a newer change, this check saves nothing.
  def initialize(edition, revision)
    @edition = edition
    @revision = revision
  end

  # True when there is more to do.
  def perform
    return false if edition.nil? || edition.revision != revision || !edition.checking?
    return false if edition.check_took_too_long? || !Lulu.enabled_for?(edition.base_variant.owning_product)

    file = edition.interior_status == "checking" ? "interior" : "cover"
    edition["#{file}_validation_id"] ? read_result(file) : start(file)
  end

  private
    attr_reader :edition, :revision

    def start(file)
      key = edition["#{file}_url"].delete_prefix(S3_BASE_URL)
      object = Aws::S3::Resource.new.bucket(S3_BUCKET).object(key)
      return fail_file(file, FILE_TOO_LARGE) if object.content_length > MAX_FILE_SIZE

      # The printing sends this to Lulu, so that a file that changed after the check is not printed.
      md5 = Digest::MD5.new
      object.get { |chunk| md5 << chunk }
      source_url = signed_download_url_for_s3_key_and_filename(key, File.basename(key), expires_in: SIGNED_S3_URL_VALID_FOR_MAXIMUM)
      validation = if file == "interior"
        api.validate_interior(source_url:, pod_package_id: edition.pod_package_id)
      else
        api.validate_cover(source_url:, pod_package_id: edition.pod_package_id, interior_page_count: edition.page_count)
      end
      save("#{file}_md5" => md5.hexdigest, "#{file}_validation_id" => validation.fetch("id"))
    rescue Aws::S3::Errors::NotFound, Aws::S3::Errors::NoSuchKey
      fail_file(file, FILE_NOT_FOUND)
    end

    def read_result(file)
      validation = api.public_send("#{file}_validation", edition["#{file}_validation_id"])
      case validation["status"]
      when "ERROR" then fail_file(file, reason(validation["errors"]))
      when "NORMALIZED" then file == "interior" ? pass_interior(validation.fetch("page_count")) : save("cover_status" => "passed")
      else true
      end
    end

    def pass_interior(page_count)
      dimensions = api.cover_dimensions(pod_package_id: edition.pod_package_id, interior_page_count: page_count)
      raise Lulu::Api::Error, "Lulu's cover size is not in points." unless dimensions["unit"] == "pt"

      save(
        "interior_status" => "passed",
        "page_count" => page_count,
        "cover_width_points" => dimensions["width"],
        "cover_height_points" => dimensions["height"],
        "cost_cents_by_country" => Lulu::LowestPrice.quote_costs(edition, page_count),
        "cover_status" => edition.cover_url && "checking",
        "check_started_at" => Time.current
      )
    rescue Lulu::Api::InvalidRequest
      fail_file("interior", FORMAT_REFUSED)
    end

    def fail_file(file, error) = save("#{file}_status" => "failed", "#{file}_error" => error)

    def reason(errors)
      errors = Array.wrap(errors).map(&:to_s)
      return FILE_NOT_FOUND if errors.empty? || errors.any? { _1.match?(FETCH_FAILURE) }

      errors.join(" ")
    end

    def save(attributes)
      saved = LuluEdition.where(id: edition.id, revision:).update_all(attributes.merge("updated_at" => Time.current))
      return false if saved.zero?

      edition.reload.checking?
    end

    def api = @_api ||= Lulu::Api.new
end
