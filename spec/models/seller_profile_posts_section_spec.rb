# frozen_string_literal: true

require "spec_helper"

describe SellerProfilePostsSection do
  describe "validations" do
    it "validates json_data with the correct schema" do
      section = build(:seller_profile_posts_section, shown_posts: [1])
      section.json_data["garbage"] = "should not be here"
      schema = JSON.parse(File.read(Rails.root.join("lib", "json_schemas", "seller_profile_posts_section.json").to_s))
      expect(JSON::Validator).to receive(:new).with(schema, insert_defaults: true, record_errors: true).and_wrap_original do |original, *args|
        validator = original.call(*args)
        expect(validator).to receive(:validate).with(section.json_data).and_call_original
        validator
      end
      section.validate
      expect(section.errors.full_messages.to_sentence).to eq("The property '#/' contains additional properties [\"garbage\"] outside of the schema when none are allowed")
    end
  end

  describe "#add_new_posts" do
    it "reads false for a section written before the flag existed, and still saves" do
      section = create(:seller_profile_posts_section)
      section.json_data = { "shown_posts" => [] }

      expect(section.add_new_posts).to be(false)
      expect(section.save).to be(true)
      expect(section.reload.add_new_posts).to be(false)
    end
  end

  describe "#layout" do
    it "reads list for a section written before the layout existed" do
      section = create(:seller_profile_posts_section)
      section.json_data = { "shown_posts" => [] }

      expect(section.layout).to eq("list")
      expect(section.save).to be(true)
    end

    it "keeps grid once the seller picks it" do
      section = create(:seller_profile_posts_section)
      section.update!(layout: "grid")

      expect(section.reload.layout).to eq("grid")
      expect(section).to be_grid
    end

    it "refuses a layout it does not render" do
      section = build(:seller_profile_posts_section, shown_posts: [])
      section.layout = "masonry"

      expect(section).not_to be_valid
    end
  end
end
