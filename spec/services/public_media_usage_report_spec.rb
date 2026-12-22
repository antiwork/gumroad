# frozen_string_literal: true

require "spec_helper"

describe PublicMediaUsageReport do
  let(:report) { described_class.new(seller: create(:user), public_files: []) }

  it "keeps one pending job during retries and reports unavailable during the failure cooldown" do
    expect(report.call).to eq("status" => "pending")
    job = ComputePublicMediaUsageJob.jobs.pop
    allow(PublicMediaUsageService).to receive(:new).and_raise("Scan failed")
    expect { ComputePublicMediaUsageJob.new.perform(*job["args"]) }.to raise_error("Scan failed")
    expect(report.call).to eq("status" => "pending")
    expect(ComputePublicMediaUsageJob.jobs.size).to eq(0)

    ComputePublicMediaUsageJob.sidekiq_retries_exhausted_block.call(job, RuntimeError.new("Scan failed"))

    2.times { expect(report.call).to eq("status" => "unavailable") }
    expect(ComputePublicMediaUsageJob.jobs.size).to eq(0)
    expect($redis.ttl(report.key)).to be_between(1, described_class::FAILURE_TTL.to_i)
    $redis.expire(report.key, 0)
    expect(report.call).to eq("status" => "pending")
    expect(ComputePublicMediaUsageJob.jobs.size).to eq(1)
  end

  it "keeps the newer scan when the old job exhausts its retries" do
    expect(report.call).to eq("status" => "pending")
    old_job = ComputePublicMediaUsageJob.jobs.pop
    $redis.expire(report.key, 0)
    expect(report.call).to eq("status" => "pending")

    ComputePublicMediaUsageJob.sidekiq_retries_exhausted_block.call(old_job, RuntimeError.new("Scan failed"))

    expect(report.call).to eq("status" => "pending")
    expect(ComputePublicMediaUsageJob.jobs.size).to eq(1)
  end

  it "lets a delayed job start a fresh scan for the same files before the replacement starts" do
    expect(report.call).to eq("status" => "pending")
    old_job = ComputePublicMediaUsageJob.jobs.pop
    $redis.expire(report.key, 0)
    expect(report.call).to eq("status" => "pending")

    ComputePublicMediaUsageJob.new.perform(*old_job["args"])

    expect(PublicMediaUsageService).not_to receive(:new)
    ComputePublicMediaUsageJob.drain
    expect(report.call).to include("status" => "ready", "ids" => [])
  end

  it "lets a delayed job run after the pending key expires" do
    report.call
    $redis.expire(report.key, 0)
    ComputePublicMediaUsageJob.drain
    expect(report.call).to include("status" => "ready", "ids" => [])
  end

  it "keeps the replacement queued when the delayed job fails" do
    report.call
    old_job = ComputePublicMediaUsageJob.jobs.pop
    $redis.expire(report.key, 0)
    report.call
    allow(PublicMediaUsageService).to receive(:new).and_raise("Scan failed")
    expect { ComputePublicMediaUsageJob.new.perform(*old_job["args"]) }.to raise_error("Scan failed")
    ComputePublicMediaUsageJob.sidekiq_retries_exhausted_block.call(old_job, RuntimeError.new("Scan failed"))

    allow(PublicMediaUsageService).to receive(:new).and_call_original
    ComputePublicMediaUsageJob.drain
    expect(report.call).to include("status" => "ready", "ids" => [])
  end

  it "ignores a job without a claim, including its final failure" do
    expect(report.call).to eq("status" => "pending")
    args = ComputePublicMediaUsageJob.jobs.first["args"].first(2)
    ComputePublicMediaUsageJob.new.perform(*args)
    ComputePublicMediaUsageJob.sidekiq_retries_exhausted_block.call({ "args" => args }, RuntimeError.new)

    expect(report.call).to eq("status" => "pending")
    expect(ComputePublicMediaUsageJob.jobs.size).to eq(1)
  end

  it "does not overwrite a new claim if the first scan finishes after it expires" do
    report.call
    old_job = ComputePublicMediaUsageJob.jobs.pop
    service = instance_double(PublicMediaUsageService)
    allow(PublicMediaUsageService).to receive(:new).and_return(service)
    allow(service).to receive(:referenced_ids) do
      $redis.expire(report.key, 0)
      expect(report.call).to eq("status" => "pending")
      Set.new
    end

    ComputePublicMediaUsageJob.new.perform(*old_job["args"])

    expect(report.call).to eq("status" => "pending")
    expect(ComputePublicMediaUsageJob.jobs.size).to eq(1)
  end

  it "releases the claim when the queue raises an error" do
    allow(ComputePublicMediaUsageJob).to receive(:perform_async).and_raise(Redis::CannotConnectError)
    expect(report.call).to eq("status" => "unavailable")
    expect($redis.get(report.key)).to be_nil
  end

  it "reports unavailable when the pending scan cannot be cached" do
    allow($redis).to receive(:eval).and_raise(Redis::CannotConnectError)
    expect(ComputePublicMediaUsageJob).not_to receive(:perform_async)

    expect(report.call).to eq("status" => "unavailable")
  end
end
