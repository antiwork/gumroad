# frozen_string_literal: true

require "spec_helper"

describe S3Deleter do
  let(:s3) { Aws::S3::Client.new }
  let(:keys) { 2.times.map { "attachments/#{SecureRandom.hex}/original/file.zip" } }

  def stored?(key)
    s3.head_object(bucket: S3_BUCKET, key:)
    true
  rescue Aws::S3::Errors::NotFound
    false
  end

  def stub_client(responses)
    Aws::S3::Client.new(stub_responses: responses).tap { allow(described_class).to receive(:client).and_return(_1) }
  end

  it "uses the deleter's credentials" do
    allow(GlobalConfig).to receive(:get).and_call_original
    allow(GlobalConfig).to receive(:get).with("S3_DELETER_ACCESS_KEY_ID").and_return("deleter-key-id")
    allow(GlobalConfig).to receive(:get).with("S3_DELETER_SECRET_ACCESS_KEY").and_return("deleter-secret")

    credentials = described_class.client.config.credentials

    expect(credentials.access_key_id).to eq("deleter-key-id")
    expect(credentials.secret_access_key).to eq("deleter-secret")
  end

  it "deletes the objects while the app's own credentials may not delete" do
    keys.each { s3.put_object(bucket: S3_BUCKET, key: _1, body: "zip") }
    deny_s3_deletes_except_by_s3_deleter

    described_class.delete!(keys)

    expect(keys.map { stored?(_1) }).to eq([false, false])
  end

  it "denies a single deletion with the app client but lets the deleter remove the object" do
    key = keys.first
    s3.put_object(bucket: S3_BUCKET, key:, body: "zip")
    deny_s3_deletes_except_by_s3_deleter

    expect { s3.delete_object(bucket: S3_BUCKET, key:) }.to raise_error(Aws::S3::Errors::AccessDenied)
    expect(stored?(key)).to be(true)
    described_class.client.delete_object(bucket: S3_BUCKET, key:)
    expect(stored?(key)).to be(false)
  end

  it "sends each key once, at most a batch of keys per request" do
    stub_const("#{described_class}::BATCH_SIZE", 1)
    client = stub_client(true)

    described_class.delete!(keys + keys)

    expect(client.api_requests.map { _1[:params][:delete][:objects] }).to eq(keys.map { [{ key: _1 }] })
  end

  it "tries every batch, then raises when S3 refuses a key though the request succeeds" do
    stub_const("#{described_class}::BATCH_SIZE", 1)
    client = stub_client(delete_objects: [{ errors: [{ key: keys.first, code: "AccessDenied", message: "Access Denied" }] }, {}])

    expect { described_class.delete!(keys) }.to raise_error(described_class::Error, "S3 could not delete 1 of 2 objects, including #{keys.first}: AccessDenied")
    expect(client.api_requests.size).to eq(2)
  end

  it "tries every batch, then raises its own error when a request fails" do
    stub_const("#{described_class}::BATCH_SIZE", 1)
    client = stub_client(delete_objects: ["ServiceUnavailable", {}])

    expect { described_class.delete!(keys) }.to raise_error(described_class::Error, /could not delete 1 of 2 objects, including #{keys.first}: Aws::S3::Errors::ServiceUnavailable/)
    expect(client.api_requests.map { _1[:params][:delete][:objects] }).to eq(keys.map { [{ key: _1 }] })
  end
end
