# frozen_string_literal: true

require "spec_helper"

describe Installment, "publishing with a moderation precheck" do
  let(:seller) { create(:user) }
  let(:installment) { create(:installment, seller:, name: "Welcome", message: "<p>Thanks for buying</p>") }
  let(:passed) { ContentModeration::ModerateRecordService::CheckResult.new(passed: true, reasons: []) }
  let(:flagged) { ContentModeration::ModerateRecordService::CheckResult.new(passed: false, reasons: ["spam"]) }

  it "reuses the precheck while the name and message are what was checked" do
    allow(ContentModeration::ModerateRecordService).to receive(:check).and_return(passed)
    precheck = installment.precheck_content_moderation

    installment.publish!(moderation_precheck: precheck)

    expect(installment.reload.published_at).to be_present
    expect(ContentModeration::ModerateRecordService).to have_received(:check).once
  end

  it "moderates again, and refuses a flagged result, when the content changed after the precheck" do
    allow(ContentModeration::ModerateRecordService).to receive(:check).and_return(passed, flagged)
    precheck = installment.precheck_content_moderation
    installment.update!(message: "<p>Buy pills at example.test</p>")

    expect { installment.publish!(moderation_precheck: precheck) }.to raise_error(ActiveRecord::RecordInvalid, /promotional spam/)

    expect(installment.reload.published_at).to be_nil
    expect(ContentModeration::ModerateRecordService).to have_received(:check).twice
  end

  it "does not let a flagged precheck of other content refuse content that passes" do
    allow(ContentModeration::ModerateRecordService).to receive(:check).and_return(flagged, passed)
    precheck = installment.precheck_content_moderation
    installment.update!(name: "Welcome aboard")

    installment.publish!(moderation_precheck: precheck)

    expect(installment.reload.published_at).to be_present
    expect(ContentModeration::ModerateRecordService).to have_received(:check).twice
  end
end
