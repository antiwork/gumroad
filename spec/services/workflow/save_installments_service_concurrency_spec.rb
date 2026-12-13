# frozen_string_literal: true

require "spec_helper"

describe Workflow::SaveInstallmentsService, "across connections" do
  include_context "with workflow saves across connections"

  let(:passed) { ContentModeration::ModerateRecordService::CheckResult.new(passed: true, reasons: []) }
  let(:flagged) { ContentModeration::ModerateRecordService::CheckResult.new(passed: false, reasons: ["spam"]) }
  let(:email_params) { { time_duration: 1, time_period: "day", send_preview_email: false, files: [] } }
  # What the emails page sends on Publish: the saved email, edited, and one that is not saved yet.
  let(:params) do
    {
      save_action_name: Workflow::SAVE_AND_PUBLISH_ACTION,
      send_to_past_customers: false,
      installments: [
        email_params.merge(id: installment.external_id, name: "Welcome, edited", message: "<p>Thanks for buying</p>"),
        email_params.merge(id: SecureRandom.uuid, name: "Follow-up", message: "<p>How is it going?</p>"),
      ],
    }
  end

  def save_and_publish
    described_class.new(seller:, params:, workflow: Workflow.find(workflow.id), preview_email_recipient: seller).process
  end

  it "does not hold the workflow row while the submitted emails are moderated on publish" do
    moderating = gate_class.new
    moderated = Queue.new
    allow(ContentModeration::ModerateRecordService).to receive(:check) do |record|
      moderated << [record.name, record.message]
      moderating.hit if Thread.current[:publish]
      passed
    end

    publish = in_thread(:publish) { save_and_publish }
    moderating.wait
    other_save = in_thread(:other) { try_lock_workflow_row }
    expect(other_save.join(10)).to eq(other_save)
    2.times { moderating.open }
    # Let the publish finish before anything can fail, so the cleanup never runs against its open transaction.
    expect(publish.join(10)).to eq(publish)

    expect(other_save.value).to eq(:locked)
    expect(publish.value).to eq([true, nil])
    expect(workflow.reload.published_at).to be_present
    expect(workflow.installments.alive.pluck(:name, :message)).to contain_exactly(["Welcome, edited", "<p>Thanks for buying</p>"], ["Follow-up", "<p>How is it going?</p>"])
    expect(workflow.installments.alive.map(&:published_at)).to all(be_present)
    # Each email is moderated once, as submitted: the publish under the lock reuses the result.
    expect(Array.new(moderated.size) { moderated.pop }).to contain_exactly(["Welcome, edited", "<p>Thanks for buying</p>"], ["Follow-up", "<p>How is it going?</p>"])
  end

  it "still refuses the publish and saves nothing when moderation flags a submitted email" do
    allow(ContentModeration::ModerateRecordService).to receive(:check) { |record| record.name == "Follow-up" ? flagged : passed }

    success, errors = save_and_publish

    expect(success).to be(false)
    expect(errors.full_messages.first).to include('The email "Follow-up"')
    expect(workflow.reload.published_at).to be_nil
    expect(workflow.installments.alive.pluck(:name, :published_at)).to eq([["Welcome", nil]])
    expect(ContentModeration::ModerateRecordService).to have_received(:check).twice
  end
end
