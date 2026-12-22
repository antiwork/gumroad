# frozen_string_literal: true

# MinIO lets any client delete, but production denies the app's own AWS credentials every delete on
# S3_BUCKET. This refuses those deletes the way S3 does there: DeleteObjects answers 200 and lists
# each key as AccessDenied. Only S3Deleter's client still deletes. In test, Active Storage shares
# S3_BUCKET, so its deletes are refused too, though production allows them in its own bucket.
module S3DeletePermissionHelpers
  def deny_s3_deletes_except_by_s3_deleter
    deleter = S3Deleter.client
    allow(S3Deleter).to receive(:client).and_return(deleter)

    allow_any_instance_of(Aws::S3::Client).to receive(:delete_object).and_wrap_original do |original, *args, **kwargs|
      params = kwargs.presence || args.first
      next original.call(*args, **kwargs) if original.receiver.equal?(deleter) || params[:bucket] != S3_BUCKET

      raise Aws::S3::Errors::AccessDenied.new(nil, "Access Denied")
    end

    allow_any_instance_of(Aws::S3::Client).to receive(:delete_objects).and_wrap_original do |original, *args, **kwargs|
      params = kwargs.presence || args.first
      next original.call(*args, **kwargs) if original.receiver.equal?(deleter) || params[:bucket] != S3_BUCKET

      errors = params[:delete][:objects].map { Aws::S3::Types::Error.new(key: _1[:key], code: "AccessDenied", message: "Access Denied") }
      Aws::S3::Types::DeleteObjectsOutput.new(deleted: [], errors:)
    end
  end
end

RSpec.configure do |config|
  config.include S3DeletePermissionHelpers
end
