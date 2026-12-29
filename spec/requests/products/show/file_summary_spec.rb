# frozen_string_literal: true

require "spec_helper"

describe "Product page file summary", js: true, type: :system do
  it "summarizes the selected version's files without naming them" do
    product = create(:product)
    category = create(:variant_category, link: product)
    { "MP3" => ["mp3", "audio", 1.megabyte], "WAV" => ["wav", "audio", 30.megabytes], "MP4" => ["mp4", "video", 50.megabytes] }.each do |name, (filetype, filegroup, size)|
      version = create(:variant, variant_category: category, name:)
      2.times do |index|
        file = create(:product_file, link: product, display_name: "#{name} take #{index}")
        file.update_columns(filetype:, filegroup:, size:)
        version.product_files << file
      end
    end
    product.update!(has_same_rich_content_for_all_variants: false)

    visit product.long_url
    expect(page).to have_radio_button("WAV")
    expect(page).not_to have_selector("[role='note']")

    choose "WAV"
    expect(page).to have_selector("[role='note']", exact_text: "Includes: 2 files · WAV · 60.0 MB")

    choose "MP4"
    expect(page).to have_selector("[role='note']", exact_text: "Includes: 2 files · MP4 · 100.0 MB")
    expect(page).to have_text("Video link provided after purchase")

    choose "MP3"
    expect(page).to have_selector("[role='note']", exact_text: "Includes: 2 files · MP3 · 2.0 MB")
    expect(page).not_to have_text("Video link provided after purchase")
    expect(page.html).not_to include("MP3 take", "WAV take", "MP4 take")
  end
end
