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
    deleted_bank_account = create(:ach_account).tap(&:mark_deleted!)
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
