# frozen_string_literal: true

require "spec_helper"

describe "Checkout in a frame on a site that puts the labels inside the fields", type: :system, js: true do
  let(:seller) { create(:named_seller) }
  let(:long_question) { "Which of our courses did you finish before this one, and what would you like to learn next?" }
  let(:product) { create(:product, user: seller, custom_fields: ["Nickname", long_question].map { create(:custom_field, seller:, name: _1) }) }
  # A field is 52 pixels high: a label of 16 and a line of 24 between two paddings of 6.
  let(:at_rest) { [16, 16, 22] }
  # As in the card fields of Stripe, a label in use keeps its font and is drawn at 16/20 of its size.
  let(:in_use) { [6, 33, 22] }
  let(:appearance) do
    {
      labels: "floating",
      rules: {
        ".Input": { border: "0", fontSize: "16px", lineHeight: "24px", padding: "6px 16px" },
        ".Label--floating": { fontSize: "12px", lineHeight: "16px" },
        ".Label--resting": { fontSize: "16px", lineHeight: "20px" },
      }
    }
  end
  # Browsers keep files of `public` for an hour, so each run needs a page of its own.
  let(:site) { Rails.root.join("public", "embedded_checkout_labels_#{SecureRandom.hex}.html") }

  before do
    Feature.activate_user(:embedded_checkout, seller)
    seller.update!(embedded_checkout_sites: ["https://example.com"])
    address = checkout_url(product: product.unique_permalink, embed: true, anchor: "appearance=#{appearance.to_json}")
    site.write(%(<!DOCTYPE html><iframe src="#{ERB::Util.html_escape(address)}" width="488" height="800"></iframe>))
  end

  after { site.delete }

  # The room over a label, under it and over the text of its field, once the label has come to rest.
  def room_around(label)
    evaluate_script(<<~JS, find_field(label))
      ((field) => {
        const fieldset = field.closest("fieldset");
        fieldset.getAnimations({ subtree: true }).forEach((animation) => animation.finish());
        const box = field.getBoundingClientRect();
        const label = fieldset.querySelector("legend label").getBoundingClientRect();
        const overText = parseFloat(getComputedStyle(field).paddingTop);
        return [label.top - box.top, box.bottom - label.bottom, overText].map(Math.round);
      })(arguments[0])
    JS
  end

  it "keeps a label in the middle of an empty field and over the text of one in use" do
    visit "/#{site.basename}"

    within_frame(find("iframe")) do
      expect(["Email address", "Nickname", "Full name", "ZIP code"].map { room_around(_1) }).to all(eq(at_rest))
      expect(room_around("Country")).to eq(in_use)

      find_field("Nickname").click
      expect(room_around("Nickname")).to eq(in_use)

      find_field("Full name").click
      expect(room_around("Nickname")).to eq(at_rest)

      fill_in "Nickname", with: "Tide"
      find_field("Full name").click
      expect(room_around("Nickname")).to eq(in_use)
    end
  end

  it "keeps a question that is too long for its field above it, whole, and the field as high as the others" do
    visit "/#{site.basename}"

    within_frame(find("iframe")) do
      field = find_field(long_question)
      2.times do
        above, whole, height = evaluate_script(<<~JS, field)
          ((field) => {
            const label = field.closest("fieldset").querySelector("legend label");
            const bottom = label.getBoundingClientRect().bottom;
            return [bottom <= field.getBoundingClientRect().top, label.scrollWidth <= label.clientWidth, field.offsetHeight];
          })(arguments[0])
        JS
        expect([above, whole, height]).to eq([true, true, 52])
        field.set("The first")
      end
    end
  end
end
