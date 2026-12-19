# frozen_string_literal: true

require "spec_helper"
require "temporalio/testing"

describe FinishPostBlastActivity, :freeze_time do
  let(:blast) { create(:blast, :just_requested, post: create(:audience_post, :published), sender: PostEmailBlast::TEMPORAL) }

  def finish = Temporalio::Testing::ActivityEnvironment.new.run(described_class, blast.id)

  it "stamps the blast complete and clears its send list" do
    $redis.rpush(RedisKey.blast_send_list(blast.id), [1, 2])

    finish

    expect(blast.reload.completed_at).to eq(Time.current)
    expect($redis.exists?(RedisKey.blast_send_list(blast.id))).to eq(false)
  end

  it "leaves a blast that ended another way" do
    blast.update!(expired_at: 1.minute.ago)

    finish

    expect(blast.reload.completed_at).to be_nil
  end
end
