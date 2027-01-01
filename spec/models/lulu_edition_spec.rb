# frozen_string_literal: true

require "spec_helper"

describe LuluEdition do
  let(:edition) { create(:lulu_edition, :passed) }
  let(:new_url) { "#{S3_BASE_URL}attachments/seller/other/original/new.pdf" }

  it "accepts only a format that we offer" do
    expect(build(:lulu_edition, pod_package_id: "0999X0999.BW.STD.PB.060UW444.MXX")).not_to be_valid
    expect(build(:lulu_edition, pod_package_id: "0850X1100.FC.STD.CW.060UW444.MXX")).to be_valid
  end

  describe "#change!" do
    it "checks both files again after a new format, and forgets what the old one gave" do
      expect { edition.change!(book_format: edition.book_format.with(binding: "CW")) }.to change { edition.revision }

      expect(edition.reload).to have_attributes(
        pod_package_id: "0600X0900.BW.STD.CW.060UW444.MXX", interior_status: "checking", interior_validation_id: nil, interior_md5: nil,
        page_count: nil, cover_width_points: nil, cost_cents_by_country: nil, shipping_cents_by_destination: nil, cover_status: nil, cover_validation_id: nil, cover_md5: nil
      )
      expect(CheckLuluEditionJob).to have_enqueued_sidekiq_job(edition.id, edition.revision)
    end

    it "checks both files again after new pages" do
      edition.change!(interior_url: new_url)

      expect(edition.reload).to have_attributes(interior_url: new_url, interior_status: "checking", page_count: nil, cover_status: nil)
    end

    it "checks only the cover after a new cover" do
      edition.change!(cover_url: new_url)

      expect(edition.reload).to have_attributes(interior_status: "passed", page_count: 200, cover_url: new_url, cover_status: "checking", cover_validation_id: nil)
      expect(CheckLuluEditionJob).to have_enqueued_sidekiq_job(edition.id, edition.revision)
    end

    it "keeps a cover waiting while there are no pages that passed" do
      edition.update!(interior_status: "failed", interior_error: "Wrong size.")
      CheckLuluEditionJob.clear

      edition.change!(cover_url: new_url)

      expect(edition.reload).to have_attributes(interior_status: "failed", interior_error: "Wrong size.", cover_status: nil)
      expect(CheckLuluEditionJob.jobs).to be_empty
    end

    it "checks nothing when nothing changed" do
      expect { edition.change!(book_format: edition.book_format) }.not_to change { edition.reload.attributes.except("updated_at") }
      expect(CheckLuluEditionJob.jobs).to be_empty
    end
  end

  describe "#ready?" do
    it "needs both files to pass" do
      expect(edition).to be_ready

      edition.cover_status = "checking"
      expect(edition).not_to be_ready
      expect(edition.shipping_cents_to("US", quantity: 1)).to be_nil
      expect(edition.shippable_country_codes).to be_empty

      edition.assign_attributes(cover_status: "passed", interior_status: "failed")
      expect(edition).not_to be_ready
    end
  end

  describe "#cost_cents_to" do
    it "adds up the copies and their shipping" do
      expect(edition.cost_cents_to("US", quantity: 1, zip_code: "10001")).to eq(855 + 629)
      expect(edition.cost_cents_to("US", quantity: 2, zip_code: "10001")).to eq(855 * 2 + 767)
      expect(edition.cost_cents_to("US", quantity: 1, zip_code: "99501")).to eq(828 + 823)
    end

    it "is nil where Lulu can't ship" do
      expect(edition.cost_cents_to("US", quantity: 3, zip_code: "10001")).to be_nil
    end
  end

  describe "#shipping_cents_to" do
    it "gives Lulu's rate for the number of copies" do
      expect([1, 2].map { edition.shipping_cents_to("US", quantity: _1) }).to eq([629, 767])
      expect(%w[CA GB].map { edition.shipping_cents_to(_1, quantity: 1) }).to eq([1302, 522])
    end

    it "gives the rate of Alaska, Hawaii and the military addresses by the ZIP code" do
      expect(%w[99501 96813 09012 96201-1234].map { edition.shipping_cents_to("US", quantity: 1, zip_code: _1) }).to eq([823] * 4)
      expect(["78701", "", "nonsense", nil].map { edition.shipping_cents_to("US", quantity: 1, zip_code: _1) }).to eq([629] * 4)
    end

    it "gives nothing for the ZIP codes of Puerto Rico and Guam" do
      expect(%w[00901 96910].map { edition.shipping_cents_to("US", quantity: 1, zip_code: _1) }).to eq([nil] * 2)
    end

    it "gives nothing for a country, a quantity or a time without a rate" do
      expect(edition.shipping_cents_to("DE", quantity: 1)).to be_nil
      expect([0, -1, 3].map { edition.shipping_cents_to("US", quantity: _1) }).to eq([nil] * 3)
      expect(create(:lulu_edition).shipping_cents_to("US", quantity: 1)).to be_nil
    end
  end

  it "ships to nobody before Lulu gave its rates" do
    expect(edition.shippable_country_codes).to eq(%w[US CA GB])
    expect(edition.shippable_country_codes(quantity: 3)).to eq([])
    expect(create(:lulu_edition).shippable_country_codes).to eq([])
  end

  it "ships to nobody while the seller's own Stripe account gets the money" do
    allow_any_instance_of(User).to receive(:has_stripe_account_connected?).and_return(true)

    expect(edition).to be_ready
    expect(edition.shippable_country_codes).to eq([])
    expect(edition.shipping_cents_to("US", quantity: 1)).to be_nil
  end
end
