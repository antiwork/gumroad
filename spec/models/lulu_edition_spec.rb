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
        page_count: nil, cover_width_points: nil, cost_cents_by_country: nil, cover_status: nil, cover_validation_id: nil, cover_md5: nil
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
end
