# frozen_string_literal: true

describe FlushBlastDeliveryDeltasJob do
  let(:blast) { create(:post_email_blast, :just_requested) }

  def acknowledge(by: 1) = PostEmailBlast.acknowledge_email_delivery(blast.id, by:)

  it "folds buffered deliveries into one row update" do
    acknowledge(by: 5)
    expect do
      acknowledge(by: 100)
      acknowledge(by: 100)
    end.not_to change { blast.reload.delivery_count }

    expect do
      described_class.new.perform
    end.to change { blast.reload.delivery_count }.from(5).to(205)
  end

  it "flushes every buffered blast in one run" do
    other = create(:post_email_blast, :just_requested)
    acknowledge(by: 5)
    PostEmailBlast.acknowledge_email_delivery(other.id, by: 9)
    PostEmailBlast.acknowledge_email_delivery(other.id, by: 2)

    described_class.new.perform

    expect(blast.reload.delivery_count).to eq(5)
    expect(other.reload.delivery_count).to eq(11)
  end

  it "keeps the delta for the next run when the row update fails" do
    acknowledge(by: 5)
    acknowledge(by: 100)

    allow(PostEmailBlast).to receive(:write_delivery_delta!).and_raise(ActiveRecord::StatementInvalid, "boom")
    expect { described_class.new.perform }.to raise_error(ActiveRecord::StatementInvalid)
    expect(blast.reload.delivery_count).to eq(5)

    allow(PostEmailBlast).to receive(:write_delivery_delta!).and_call_original
    described_class.new.perform
    expect(blast.reload.delivery_count).to eq(105)
  end

  it "is scheduled every minute" do
    schedule = YAML.load_file(Rails.root.join("config", "sidekiq_schedule.yml"))
    expect(schedule["flush_blast_delivery_deltas"]).to include(
      "cron" => "* * * * *",
      "class" => "FlushBlastDeliveryDeltasJob"
    )
  end
end
