# frozen_string_literal: true

require "spec_helper"

describe CheckoutDesign do
  let(:seller) { create(:user) }
  let(:design) { { enabled: true, font: "Inter", background_color: "#101010", highlight_color: "#00aaff", border_radius: "large", spacing: "spacious" } }

  before { Feature.activate_user(described_class::FEATURE, seller) }

  describe ".applied_to" do
    it "returns the saved design while it is on" do
      expect(described_class.applied_to(seller)).to be_nil

      seller.update!(checkout_design: design)
      expect(described_class.applied_to(seller)).to have_attributes(font: "Inter", spacing_css: "0.28rem")

      Feature.deactivate_user(described_class::FEATURE, seller)
      expect(described_class.applied_to(seller)).to be_nil
    end

    it "leaves out what follows the store theme" do
      seller.update!(checkout_design: design.merge(font: nil, background_color: nil))

      expect(described_class.applied_to(seller).theme_attributes).to eq("highlight_color" => "#00aaff", "border_radius" => "large")
    end

    it "keeps the values of a design that is turned off without applying it" do
      seller.update!(checkout_design: design)
      seller.update!(checkout_design: design.merge(enabled: false))

      expect(described_class.applied_to(seller)).to be_nil
      expect(described_class.for_editing(seller).font).to eq("Inter")
    end

    it "ignores a stored value that is no longer allowed" do
      seller.update!(checkout_design: design)
      seller.json_data["checkout_design"]["font"] = "Papyrus"
      seller.save!(validate: false)

      expect(described_class.applied_to(seller.reload)).to be_nil
    end
  end

  it "does not store the store theme for a seller who never turned a design on" do
    seller.update!(checkout_design: design.merge(enabled: false))

    expect(seller.reload.checkout_design).to be_nil
  end

  it "lets an unrelated setting save when the stored design is no longer allowed" do
    seller.update!(checkout_design: design)
    seller.json_data["checkout_design"]["font"] = "Papyrus"
    seller.save!(validate: false)

    expect(seller.reload.update(review_reminder_message: "Hello")).to eq(true)
  end
end
