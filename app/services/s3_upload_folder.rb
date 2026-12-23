# frozen_string_literal: true

# The bucket is shared by every seller, and a URL inside it is only the uploader's own when its key
# sits in the folder the uploader was given: attachments/<uploader's external id>/... . Used to
# decide whether a stored URL may be attached to another record (see WithProductFiles and
# ProductReview::UpdateService).
module S3UploadFolder
  extend self

  # The second segment of a well-formed attachments/ key: the uploader's external id, or a random
  # guid for transfers, renames and older uploads. nil when the URL is not in the bucket, outside
  # attachments/ or malformed: an empty, "." or ".." segment (literal or percent-encoded), or an
  # encoded path separator. Such a key can climb out of the folder whose name it carries.
  def from_url(url)
    return unless url.is_a?(String) && url.start_with?(S3_BASE_URL)

    key = url.delete_prefix(S3_BASE_URL)
    segments = key.split("/", -1)
    return if key.match?(/%2f|%5c|\\/i) || segments.any? { invalid_segment?(_1) }

    segments.second if segments.length > 2 && segments.first == "attachments"
  end

  private
    def invalid_segment?(segment)
      return true if segment.empty? || segment == "." || segment == ".."

      decoded = CGI.unescape(segment)
      decoded == "." || decoded == ".."
    end
end
