# frozen_string_literal: true

require "spec_helper"

describe SensitiveFieldEncryption do
  let(:passphrase) { GlobalConfig.get("STRONGBOX_GENERAL_PASSWORD") }
  let(:prefix) { SensitiveFieldEncryption::Lock::PREFIX }

  def stub_key(value)
    allow(GlobalConfig).to receive(:get).and_call_original
    allow(GlobalConfig).to receive(:get).with(SensitiveFieldEncryption::KEY_NAME).and_return(value)
  end

  it "stores tax IDs as AES-256-GCM ciphertext and hides them when no passphrase is given" do
    compliance_info = create(:user_compliance_info, individual_tax_id: "000000000", business_tax_id: "111111111").reload

    expect(compliance_info[:individual_tax_id]).to start_with(prefix)
    expect(compliance_info[:individual_tax_id]).not_to include("000000000")
    expect(compliance_info.individual_tax_id.decrypt(passphrase)).to eq("000000000")
    expect(compliance_info.business_tax_id.decrypt(passphrase)).to eq("111111111")
    expect(compliance_info.individual_tax_id.decrypt).to eq("*encrypted*")
  end

  it "encrypts bank account numbers and guardian tax IDs the same way" do
    bank_account = create(:ach_account, account_number: "1112121234").reload
    guardian = create(:guardian, individual_tax_id: "222222222").reload

    expect(bank_account[:account_number]).to start_with(prefix)
    expect(bank_account.account_number.decrypt(passphrase)).to eq("1112121234")
    expect(guardian[:individual_tax_id]).to start_with(prefix)
    expect(guardian.individual_tax_id.decrypt(passphrase)).to eq("222222222")
  end

  it "still decrypts RSA ciphertext written before the switch" do
    stub_key(nil)
    compliance_info = create(:user_compliance_info, individual_tax_id: "000000000")
    stub_key(ENV.fetch(SensitiveFieldEncryption::KEY_NAME))

    legacy = UserComplianceInfo.find(compliance_info.id)
    expect(legacy[:individual_tax_id]).not_to start_with(prefix)
    expect(legacy.individual_tax_id.decrypt(passphrase)).to eq("000000000")
  end

  it "round-trips the exact bytes of a legacy value that is not valid UTF-8" do
    stub_key(nil)
    compliance_info = create(:user_compliance_info, individual_tax_id: "1234\xFF".b)
    stub_key(ENV.fetch(SensitiveFieldEncryption::KEY_NAME))
    legacy_plaintext = UserComplianceInfo.find(compliance_info.id).individual_tax_id.decrypt(passphrase)

    compliance_info = create(:user_compliance_info, individual_tax_id: legacy_plaintext).reload

    expect(compliance_info[:individual_tax_id]).to start_with(prefix)
    expect(compliance_info.individual_tax_id.decrypt(passphrase).bytes).to eq(legacy_plaintext.bytes)
  end

  it "refuses a value copied from another field" do
    compliance_info = create(:user_compliance_info, individual_tax_id: "000000000", business_tax_id: "111111111").reload
    compliance_info[:business_tax_id] = compliance_info[:individual_tax_id]

    expect { compliance_info.business_tax_id.decrypt(passphrase) }.to raise_error(ActiveSupport::MessageEncryptor::InvalidMessage)
  end
end
