# frozen_string_literal: true

require "spec_helper"

describe LuluPrintJob do
  describe "#settle_cost!" do
    let(:job) { create(:lulu_print_job, :sent) }
    let(:purchase) { job.purchase }

    before { stub_const("GUMROAD_ADMIN_ID", create(:admin_user).id) }

    def balance_cents = purchase.seller.reload.unpaid_balance_cents

    it "gives the seller the cost back once when Lulu does not print the copy, and takes it again when it is sent after all" do
      %w[in_production shipped].each { |status| job.update!(status:) }
      expect(balance_cents).to eq(0)

      %w[refused rejected canceled].each do |status|
        expect { job.update!(status:) }.not_to have_enqueued_mail(ContactingCreatorMailer, :credit_notification)
        job.settle_cost!
        expect(balance_cents).to eq(14_84)
      end

      job.update!(status: "pending")
      expect(balance_cents).to eq(0)
    end

    it "waits for the end of the second attempt" do
      second = job.try_again!
      job.update!(status: "rejected")
      expect(balance_cents).to eq(0)

      second.update!(status: "rejected")
      expect(balance_cents).to eq(14_84)
    end

    it "gives nothing back while a dispute stands, because the seller has our whole fee back then" do
      purchase.update!(chargeback_date: Time.current)
      job.update!(status: "canceled")
      expect(balance_cents).to eq(0)

      purchase.update!(chargeback_reversed: true)
      job.settle_cost!
      expect(balance_cents).to eq(14_84)
    end

    it "reconciles a canceled copy after each partial fraud refund" do
      job.update!(status: "canceled")
      expect(balance_cents).to eq(14_84)

      [11_13, 7_42].each do |amount|
        ProcessLuluPrintJobJob.clear
        create(:refund, purchase:, amount_cents: 25, is_for_fraud: true)
        expect(ProcessLuluPrintJobJob).to have_enqueued_sidekiq_job(job.id)
        ProcessLuluPrintJobJob.drain
        expect(balance_cents).to eq(amount)
      end
    end

    it "restores the credit when the partial fraud refund fails and its balance is reversed" do
      job.update!(status: "canceled")
      refund = create(:refund, purchase:, amount_cents: 25, is_for_fraud: true)
      ProcessLuluPrintJobJob.drain
      expect(balance_cents).to eq(11_13)

      refund.update!(status: "failed", balance_reversed_on_failure: true)
      ProcessLuluPrintJobJob.drain

      expect(balance_cents).to eq(14_84)
    end

    it "leaves out the part that a refund for fraud gave back" do
      create(:refund, purchase:, amount_cents: 25, is_for_fraud: true)

      job.update!(status: "canceled")

      expect(balance_cents).to eq(11_13)
    end

    it "gives back only what an earlier refund kept while a dispute stands" do
      create(:refund, purchase:, amount_cents: 25)
      create(:refund, purchase:, amount_cents: 25, is_for_fraud: true)
      purchase.update!(chargeback_date: Time.current)

      job.update!(status: "canceled")

      expect(balance_cents).to eq(3_71)
    end

    it "leaves the cost of a refunded sale with the seller when the buyer's bank opens a dispute later" do
      create(:refund, purchase:, amount_cents: 100)
      job.update!(status: "canceled")
      expect(balance_cents).to eq(14_84)

      purchase.update!(chargeback_date: Time.current)
      expect { job.settle_cost! }.not_to change(Credit, :count)
      expect(balance_cents).to eq(14_84)
    end
  end
end
