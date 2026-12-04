# frozen_string_literal: true

require "spec_helper"

describe StrongboxRsaDecryptor do
  include StrongboxCiphertextHelper

  it "leaves new tax IDs and account numbers to Active Record Encryption" do
    compliance_info = create(:user_compliance_info, individual_tax_id: "000000000", business_tax_id: "111111111")
    bank_account = create(:ach_account, account_number: "1112121234")
    guardian = create(:guardian, individual_tax_id: "222222222")

    [[compliance_info, :individual_tax_id], [compliance_info, :business_tax_id], [bank_account, :account_number], [guardian, :individual_tax_id]].each do |record, field|
      expect(ActiveRecord::Encryption.encryptor.encrypted?(read_raw(record, field))).to be(true)
    end
    expect(UserComplianceInfo.find(compliance_info.id).individual_tax_id).to eq("000000000")
    expect(BankAccount.find(bank_account.id).account_number).to eq("1112121234")
    expect(Guardian.find(guardian.id).individual_tax_id).to eq("222222222")
  end

  it "reads values still stored as RSA ciphertext, byte for byte" do
    compliance_info = create(:user_compliance_info)
    write_rsa_ciphertext(compliance_info, :individual_tax_id, "1234\xFF".b)

    expect(UserComplianceInfo.find(compliance_info.id).individual_tax_id.bytes).to eq("1234\xFF".b.bytes)
  end

  it "reads an empty column as an empty string, as strongbox did" do
    compliance_info = create(:user_compliance_info)
    write_raw(compliance_info, :individual_tax_id, "")

    expect(UserComplianceInfo.find(compliance_info.id).individual_tax_id).to eq("")
  end

  it "raises instead of returning garbage for RSA ciphertext it cannot decrypt" do
    compliance_info = create(:user_compliance_info)
    write_raw(compliance_info, :individual_tax_id, OpenSSL::PKey::RSA.new(2048).public_encrypt("000000000"))

    expect { UserComplianceInfo.find(compliance_info.id).individual_tax_id }.to raise_error(ActiveRecord::Encryption::Errors::Decryption)
  end
end
