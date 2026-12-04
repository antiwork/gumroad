# frozen_string_literal: true

require "spec_helper"

describe Onetime::ReencryptStrongboxFields do
  include StrongboxCiphertextHelper

  def encrypted?(record, field)
    ActiveRecord::Encryption.encryptor.encrypted?(read_raw(record, field))
  end

  it "rewrites RSA ciphertext with Active Record Encryption, soft-deleted rows included, and skips it on a rerun" do
    compliance_info = create(:user_compliance_info)
    bank_account = create(:ach_account)
    deleted_bank_account = create(:ach_account, account_number: "3334343456", account_number_last_four: "3456").tap(&:mark_deleted!)
    guardian = create(:guardian)
    write_rsa_ciphertext(compliance_info, :individual_tax_id, "000000000")
    write_rsa_ciphertext(compliance_info, :business_tax_id, "111111111")
    write_rsa_ciphertext(bank_account, :account_number, "1112121234")
    write_rsa_ciphertext(deleted_bank_account, :account_number, "3334343456")
    write_rsa_ciphertext(guardian, :individual_tax_id, "222222222")

    expect(described_class.process(batch_size: 2)).to be_empty

    [[compliance_info, :individual_tax_id, "000000000"], [compliance_info, :business_tax_id, "111111111"],
     [bank_account, :account_number, "1112121234"], [deleted_bank_account, :account_number, "3334343456"],
     [guardian, :individual_tax_id, "222222222"]].each do |record, field, plaintext|
      expect(encrypted?(record, field)).to be(true)
      expect(record.class.unscoped.find(record.id).public_send(field)).to eq(plaintext)
    end
    rewritten = read_raw(guardian, :individual_tax_id)
    expect(described_class.process).to be_empty
    expect(read_raw(guardian, :individual_tax_id)).to eq(rewritten)
  end

  it "rewrites an empty column, which still reads as an empty string" do
    compliance_info = create(:user_compliance_info)
    write_raw(compliance_info, :individual_tax_id, "")

    expect(described_class.process).to be_empty
    expect(encrypted?(compliance_info, :individual_tax_id)).to be(true)
    expect(UserComplianceInfo.find(compliance_info.id).individual_tax_id).to eq("")
  end

  it "leaves values that do not look like a tax ID or account number in place, and reports them" do
    garbage = create(:user_compliance_info)
    mismatched = create(:ach_account)
    write_rsa_ciphertext(garbage, :individual_tax_id, "\xFF\xFE#{"0" * 80}".b)
    write_rsa_ciphertext(mismatched, :account_number, "1112125678")

    expect(described_class.process).to eq("UserComplianceInfo" => [garbage.id], "BankAccount" => [mismatched.id])
    expect(encrypted?(garbage, :individual_tax_id)).to be(false)
    expect(encrypted?(mismatched, :account_number)).to be(false)
    expect(BankAccount.find(mismatched.id).account_number).to eq("1112125678")
  end

  it "writes nothing on a dry run and reports the rows a real run would leave" do
    readable = create(:user_compliance_info)
    garbage = create(:user_compliance_info)
    write_rsa_ciphertext(readable, :individual_tax_id, "000000000")
    write_rsa_ciphertext(garbage, :individual_tax_id, "\xFF\xFE".b)

    expect(described_class.process(dry_run: true)).to eq("UserComplianceInfo" => [garbage.id])
    expect(encrypted?(readable, :individual_tax_id)).to be(false)

    expect(described_class.process).to eq("UserComplianceInfo" => [garbage.id])
    expect(encrypted?(readable, :individual_tax_id)).to be(true)
  end

  it "reports rows it cannot decrypt and keeps going" do
    unreadable = create(:user_compliance_info)
    readable = create(:user_compliance_info)
    write_raw(unreadable, :individual_tax_id, OpenSSL::PKey::RSA.new(2048).public_encrypt("000000000"))
    write_rsa_ciphertext(readable, :individual_tax_id, "333333333")

    expect(described_class.process).to eq("UserComplianceInfo" => [unreadable.id])
    expect(encrypted?(readable, :individual_tax_id)).to be(true)
    expect(encrypted?(unreadable, :individual_tax_id)).to be(false)
  end
end
