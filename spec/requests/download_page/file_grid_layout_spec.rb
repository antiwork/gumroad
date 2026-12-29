# frozen_string_literal: true

require "spec_helper"

describe "Download Page – content page file layout", type: :system, js: true do
  include ProductEditPageHelpers

  let(:seller) { create(:named_seller) }
  let(:buyer) { create(:user) }
  let(:product) { create(:product, user: seller) }
  let(:image_file) do
    create(:product_file, link: product, url: "#{S3_BASE_URL}specs/kFDzu.png", filetype: "png", filegroup: "image", display_name: "Cover art").tap do |file|
      file.thumbnail.attach(io: File.open(Rails.root.join("spec/support/fixtures/smilie.png")), filename: "smilie.png")
    end
  end
  let(:pdf_file) { create(:readable_document, link: product, display_name: "Handbook") }
  let!(:content_page) do
    description = [image_file, pdf_file].map { { "type" => "fileEmbed", "attrs" => { "id" => _1.external_id, "uid" => SecureRandom.uuid } } }
    create(:rich_content, entity: product, description:)
  end
  let(:url_redirect) { create(:url_redirect, link: product, purchase: create(:purchase, link: product, purchaser: buyer)) }
  let(:grid) { "[role=list][aria-label=Files]" }

  it "shows a page's files as rows until the seller sets that page to a grid" do
    login_as buyer
    visit "/d/#{url_redirect.token}"
    expect(page).to have_embed(name: "Cover art")
    expect(page).to have_embed(name: "Handbook")
    expect(page).not_to have_selector(grid)

    login_as seller
    visit "#{edit_link_path(product.unique_permalink)}/content"
    click_on "Files: List"
    find("[role=menuitemradio]", text: "Show files as a grid").click
    expect(page).to have_button("Files: Grid")
    save_change
    expect(content_page.reload.layout).to eq("grid")

    visit "#{edit_link_path(product.unique_permalink)}/content"
    expect(page).to have_button("Files: Grid")

    # login_as signs in whichever request comes next, so leave the editor and wait for the ones it already sent.
    page.reset!
    login_as buyer
    visit "/d/#{url_redirect.token}"
    within grid do
      expect(page).to have_selector("article", count: 2)
      within find("article", text: "Cover art") do
        expect(page).to have_selector("figure img[src*='#{image_file.thumbnail.key}']")
        expect(page).to have_link("Download")
        expect(page).to have_button("View")
      end
      within find("article", text: "Handbook") do
        expect(page).not_to have_selector("img")
        expect(page).to have_selector("figure svg")
        expect(page).to have_link("Download")
      end
    end
    expect(page).not_to have_selector(".embed")
  end
end
