# frozen_string_literal: true

require "spec_helper"

describe Product::PublicationStatus do
  let(:seller) { create(:user) }

  it "reads as unpublished for a draft and for a product with checkout turned off" do
    draft = create(:product, user: seller, draft: true)
    disabled = create(:product, user: seller)
    disabled.update!(purchase_disabled_at: Time.current)

    expect(draft.publication_status).to eq("unpublished")
    expect(disabled.publication_status).to eq("unpublished")
  end

  it "reads as preorder for a product taking preorders" do
    expect(create(:product, user: seller, is_in_preorder_state: true).publication_status).to eq("preorder")
  end

  it "reads as published for a live product" do
    expect(create(:product, user: seller).publication_status).to eq("published")
  end
end
