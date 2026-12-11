# frozen_string_literal: true

require "spec_helper"

describe Serr::DryRun do
  let(:period_start) { Date.new(2025, 1, 1) }
  let(:rates) { { Date.new(2025, 1, 1) => "1.6", Date.new(2025, 4, 1) => "1.55" } }
  let(:platform) do
    Serr::Lodgment.gumroad_platform(arn: "123456789012", contact_name: "Tax Team", contact_email: "tax@example.com",
                                    signatory_name: "Jane Signer", signatory_id: "signer@example.com")
  end
  let(:dry_run) { described_class.new(period_start:, aud_per_usd_by_quarter: rates, platform:) }
  let(:complete_seller) { create(:user) }
  let(:seller_without_phone) { create(:user) }

  before do
    [complete_seller, seller_without_phone].each do |seller|
      create(:user_compliance_info, user: seller, created_at: Time.utc(2024, 12, 1), country: "Australia", state: "Victoria", city: "Melbourne",
                                    zip_code: "3000", phone: seller == complete_seller ? "0398765432" : nil)
      create(:australian_bank_account, user: seller, created_at: Time.utc(2024, 12, 1))
      create(:purchase, link: create(:product, user: seller), seller:, price_cents: 2_000, purchase_state: "successful",
                        created_at: Time.utc(2025, 2, 1))
    end
  end

  it "counts the reportable sellers and the missing field of each seller it leaves out" do
    summary = nil
    Dir.mktmpdir do |directory|
      summary = dry_run.run(directory, max_sellers: 100)
      rows = CSV.read(File.join(directory, "dry_run_rejected_sellers.csv"))
      expect(rows).to eq([["Seller ID", "Missing"], [seller_without_phone.external_id, "phone"]])
      expect(JSON.parse(File.read(File.join(directory, "state.json")))).to include("done" => true)
    end

    expect(summary).to include(done: true, included: 1, rejected: 1, rejection_reasons: { "phone" => 1 })
  end

  it "stops at the count, resumes after the last candidate it examined, and does not count a seller twice" do
    Dir.mktmpdir do |directory|
      first = dry_run.run(directory, max_sellers: 1)
      expect(first[:done]).to be(false)
      expect(first[:included] + first[:rejected]).to eq(1)

      second = described_class.new(period_start:, aud_per_usd_by_quarter: rates, platform:).run(directory, max_sellers: 100, resume: true)
      expect(second).to include(done: true, included: 1, rejected: 1, rejection_reasons: { "phone" => 1 })

      expect(CSV.read(File.join(directory, "dry_run_rejected_sellers.csv")).size).to eq(2)
    end
  end

  it "walks the sellers in user_id order even when the newer compliance record belongs to a lower user_id" do
    lower_id_seller = create(:user)
    higher_id_seller = create(:user)
    # The higher user_id seller's record is written FIRST, so its row id is the lower of the two:
    # a walk that trusted row order would reach the higher user_id seller first and, stopping at a
    # count there, move the cursor past the other one.
    [higher_id_seller, lower_id_seller].each do |seller|
      create(:user_compliance_info, user: seller, created_at: Time.utc(2024, 12, 1), country: "Australia", state: "Victoria", city: "Melbourne",
                                    zip_code: "3000", phone: nil)
      create(:australian_bank_account, user: seller, created_at: Time.utc(2024, 12, 1))
      create(:purchase, link: create(:product, user: seller), seller:, price_cents: 2_000,
                        purchase_state: "successful", created_at: Time.utc(2025, 2, 1))
    end

    Dir.mktmpdir do |whole_dir|
      Dir.mktmpdir do |chunk_dir|
        whole = dry_run.run(whole_dir, max_sellers: 1_000)
        summary = dry_run.run(chunk_dir, max_sellers: 1)
        summary = dry_run.run(chunk_dir, max_sellers: 1, resume: true) until summary[:done]

        expect(summary[:included] + summary[:rejected])
          .to eq(whole[:included] + whole[:rejected]), "a chunked walk visited a different number of sellers"
        ids = CSV.read(File.join(chunk_dir, "dry_run_rejected_sellers.csv")).drop(1).map(&:first)
        expect(ids.tally.values.uniq).to eq([1]), "a seller was written twice: #{ids.tally.select { |_, n| n > 1 }}"
      end
    end
  end

  it "drops the rows of a chunk that was killed before it saved its state, so the rerun writes each seller once" do
    Dir.mktmpdir do |directory|
      dry_run.run(directory, max_sellers: 1)
      state = File.read(File.join(directory, "state.json"))
      csv = File.read(File.join(directory, "dry_run_rejected_sellers.csv"))

      # The killed chunk: its rows reached the CSV, its state never did.
      File.write(File.join(directory, "dry_run_rejected_sellers.csv"), "#{csv}orphan-1,phone\norphan-2,phone\n")

      summary = dry_run.run(directory, max_sellers: 100, resume: true)
      expect(File.read(File.join(directory, "state.json"))).not_to eq(state)
      expect(summary).to include(done: true, included: 1, rejected: 1)
      expect(CSV.read(File.join(directory, "dry_run_rejected_sellers.csv")))
        .to eq([["Seller ID", "Missing"], [seller_without_phone.external_id, "phone"]])
    end
  end

  it "refuses a rejection CSV it did not start, and one that lost the rows of a finished chunk" do
    Dir.mktmpdir do |directory|
      csv_path = File.join(directory, "dry_run_rejected_sellers.csv")
      File.write(csv_path, "Seller ID,Missing\nfrom-a-lodgment,phone\n")
      expect { dry_run.run(directory, max_sellers: 100) }.to raise_error(ArgumentError, /without a state.json/)
      expect(File.read(csv_path)).to include("from-a-lodgment")
    end

    Dir.mktmpdir do |directory|
      dry_run.run(directory, max_sellers: 100)
      File.write(File.join(directory, "dry_run_rejected_sellers.csv"), "")
      expect { dry_run.run(directory, max_sellers: 100, resume: true) }.to raise_error(ArgumentError, /shorter/)
    end
  end

  it "refuses to resume a directory that lost its files, and to start over one that holds a run" do
    Dir.mktmpdir do |directory|
      expect { dry_run.run(directory, max_sellers: 1, resume: true) }.to raise_error(ArgumentError, /no dry run to resume/)
      dry_run.run(directory, max_sellers: 1)
      expect { dry_run.run(directory, max_sellers: 1) }.to raise_error(ArgumentError, /resume: true/)
    end
  end

  it "refuses to run while another job holds the directory" do
    Dir.mktmpdir do |directory|
      File.open(File.join(directory, "lock"), File::RDWR | File::CREAT) do |lock|
        lock.flock(File::LOCK_EX)
        expect { dry_run.run(directory, max_sellers: 100) }.to raise_error(ArgumentError, /Another dry run/)
      end
      expect(dry_run.run(directory, max_sellers: 100)).to include(done: true)
    end
  end

  it "stops loading compliance records once it reaches the count" do
    stub_const("Serr::SellerRecords::BATCH_SIZE", 1)
    Dir.mktmpdir do |directory|
      # One grouped lookup per batch of candidates: a chunk of one seller reads one batch, not all.
      lookups = 0
      counter = ->(*, payload) { lookups += 1 if payload[:sql].include?("MAX(`user_compliance_info`.`id`)") }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        dry_run.run(directory, max_sellers: 1)
      end
      expect(lookups).to eq(1)
    end
  end

  it "refuses a directory that holds another period's dry run" do
    Dir.mktmpdir do |directory|
      dry_run.run(directory, max_sellers: 1)
      other = described_class.new(period_start: Date.new(2025, 7, 1), platform:,
                                  aud_per_usd_by_quarter: { Date.new(2025, 7, 1) => "1.5", Date.new(2025, 10, 1) => "1.5" })

      expect { other.run(directory, max_sellers: 1, resume: true) }.to raise_error(ArgumentError, /2025-01-01/)
    end
  end

  it "moves the cursor past Australian candidates that have no sale in the period" do
    stub_const("Serr::SellerRecords::BATCH_SIZE", 1)
    idle_seller = create(:user)
    create(:user_compliance_info, user: idle_seller, created_at: Time.utc(2024, 12, 1), country: "Australia", state: "Victoria", city: "Melbourne",
                                  zip_code: "3000")
    create(:purchase, link: create(:product, user: idle_seller), seller: idle_seller, price_cents: 2_000,
                      purchase_state: "successful", created_at: Time.utc(2020, 2, 1))

    Dir.mktmpdir do |directory|
      dry_run.run(directory, max_sellers: 2)
      summary = dry_run.run(directory, max_sellers: 1, resume: true)
      expect(summary).to include(done: true, cursor: idle_seller.id, included: 1, rejected: 1)
    end
  end

  it "keeps a finished run as it was saved, and rejects a seller limit that is not a positive integer" do
    Dir.mktmpdir do |directory|
      finished = dry_run.run(directory, max_sellers: 100)
      late_seller = create(:user)
      create(:user_compliance_info, user: late_seller, created_at: Time.utc(2024, 12, 1), country: "Australia", state: "Victoria", city: "Melbourne",
                                    zip_code: "3000", phone: nil)
      create(:australian_bank_account, user: late_seller, created_at: Time.utc(2024, 12, 1))
      create(:purchase, link: create(:product, user: late_seller), seller: late_seller, price_cents: 2_000,
                        purchase_state: "successful", created_at: Time.utc(2025, 2, 1))

      expect(dry_run.run(directory, max_sellers: 100, resume: true)).to eq(finished)
    end

    Dir.mktmpdir do |directory|
      [nil, 0].each do |limit|
        expect { dry_run.run(directory, max_sellers: limit) }.to raise_error(ArgumentError, /positive integer/)
      end
      expect(Dir.children(directory)).to be_empty
    end
  end
end
