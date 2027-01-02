# frozen_string_literal: true

require "spec_helper"

describe LibraryWelcomePresenter do
  let(:buyer) { create(:user) }
  let(:presenter) { described_class.new(buyer) }

  describe "#products" do
    it "lists the newest purchases of the library, with their covers" do
      stub_const("LibraryWelcomePresenter::MAX_PRODUCTS", 2)
      create(:purchase, purchaser: buyer)
      with_cover = create(:purchase, purchaser: buyer, link: create(:thumbnail).product)
      course = create(:purchase, purchaser: buyer, link: create(:product, native_type: "course"))
      create(:refunded_purchase, purchaser: buyer)
      create(:purchase, purchaser: buyer, is_deleted_by_buyer: true)

      expect(presenter.products).to eq([
                                         { id: course.external_id, thumbnail_url: nil, native_type: "course" },
                                         { id: with_cover.external_id, thumbnail_url: with_cover.link.thumbnail_or_cover_url, native_type: "digital" },
                                       ])
      expect(with_cover.link.thumbnail_or_cover_url).to be_present
    end
  end

  describe "#ready?" do
    it "waits for the purchases that the job still has to attach" do
      expect(presenter).to be_ready

      purchase = create(:purchase, purchaser: nil, email: buyer.email)
      expect(presenter).not_to be_ready

      purchase.update!(purchaser: buyer)
      expect(presenter).to be_ready
    end

    it "does not wait for purchases that never join the library" do
      create(:purchase, purchaser: nil, email: buyer.email, is_reassignment_locked: true)
      create(:refunded_purchase, purchaser: nil, email: buyer.email)

      expect(presenter).to be_ready
    end
  end
end
