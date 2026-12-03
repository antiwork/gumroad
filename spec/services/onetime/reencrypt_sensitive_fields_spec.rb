# frozen_string_literal: true

require "spec_helper"

describe Onetime::ReencryptSensitiveFields do
  let(:passphrase) { GlobalConfig.get("STRONGBOX_GENERAL_PASSWORD") }
  let(:prefix) { SensitiveFieldEncryption::Lock::PREFIX }
  let(:key) { ENV.fetch(SensitiveFieldEncryption::KEY_NAME) }

  def stub_key(value)
    allow(GlobalConfig).to receive(:get).and_call_original
    allow(GlobalConfig).to receive(:get).with(SensitiveFieldEncryption::KEY_NAME).and_return(value)
  end

  it "rewrites RSA ciphertext as AES-256-GCM, keeping the plaintext, and skips it on a rerun" do
    stub_key(nil)
    compliance_info = create(:user_compliance_info, individual_tax_id: "000000000", business_tax_id: "111111111")
    bank_account = create(:ach_account, account_number: "1112121234")
    guardian = create(:guardian, individual_tax_id: "222222222")
    deleted_bank_account = create(:ach_account, account_number: "3334343456").tap(&:mark_deleted!)
    stub_key(key)

    described_class.process(batch_size: 2)

    [
      [UserComplianceInfo.find(compliance_info.id), :individual_tax_id, "000000000"],
      [UserComplianceInfo.find(compliance_info.id), :business_tax_id, "111111111"],
      [BankAccount.find(bank_account.id), :account_number, "1112121234"],
      [BankAccount.unscoped.find(deleted_bank_account.id), :account_number, "3334343456"],
      [Guardian.find(guardian.id), :individual_tax_id, "222222222"],
    ].each do |record, field, plaintext|
      expect(record[field]).to start_with(prefix)
      expect(record.public_send(field).decrypt(passphrase)).to eq(plaintext)
    end
    expect(described_class.process).to be_empty
  end

  it "leaves a row alone if it changed after being read" do
    stub_key(nil)
    compliance_info = create(:user_compliance_info, individual_tax_id: "000000000")
    stub_key(key)
    replacement = create(:user_compliance_info, individual_tax_id: "333333333").reload[:individual_tax_id]
    allow_any_instance_of(SensitiveFieldEncryption::Lock).to receive(:decrypt).and_wrap_original do |original, *args|
      UserComplianceInfo.where(id: compliance_info.id).update_all(individual_tax_id: replacement)
      original.call(*args)
    end

    described_class.process

    expect(UserComplianceInfo.find(compliance_info.id)[:individual_tax_id]).to eq(replacement)
  end

  it "refuses to run before the key is provisioned" do
    stub_key(nil)

    expect { described_class.process }.to raise_error(RuntimeError, "#{SensitiveFieldEncryption::KEY_NAME} is not set")
  end
end
