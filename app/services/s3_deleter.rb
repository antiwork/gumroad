# frozen_string_literal: true

# The app's own AWS credentials are denied every delete on S3_BUCKET, so deletes there use the
# deleter's. DeleteObjects answers 200 even when S3 refuses every key, so a refused key raises
# instead of leaving the object behind unnoticed.
module S3Deleter
  # DeleteObjects takes at most this many keys per request.
  BATCH_SIZE = 1_000

  class Error < StandardError; end

  def self.client
    Aws::S3::Client.new(
      region: AWS_DEFAULT_REGION,
      credentials: Aws::Credentials.new(GlobalConfig.get("S3_DELETER_ACCESS_KEY_ID"), GlobalConfig.get("S3_DELETER_SECRET_ACCESS_KEY")),
    )
  end

  # Tries every batch before raising, so a refused key or a failed request does not keep the other
  # batches' keys in S3.
  def self.delete!(keys)
    keys = keys.uniq
    s3 = client
    failures = keys.each_slice(BATCH_SIZE).flat_map do |batch|
      s3.delete_objects(bucket: S3_BUCKET, delete: { objects: batch.map { { key: _1 } }, quiet: true }).errors.map { [_1.key, _1.code] }
    rescue Aws::Errors::ServiceError, Seahorse::Client::NetworkingError, Aws::Errors::MissingCredentialsError => e
      batch.map { [_1, "#{e.class}: #{e.message}"] }
    end
    return if failures.empty?

    key, reason = failures.first
    raise Error, "S3 could not delete #{failures.size} of #{keys.size} objects, including #{key}: #{reason}"
  end
end
