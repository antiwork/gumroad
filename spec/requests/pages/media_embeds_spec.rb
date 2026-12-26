# frozen_string_literal: true

require "spec_helper"

describe "Media embeds in the Pages editor", type: :system, js: true do
  let(:seller) { create(:named_seller) }
  let!(:seller_page) { create(:user_page, pageable: seller, slug: "about", title: "About", content: "<p>Hello</p>") }

  before do
    WebMock.stub_request(:get, %r{\Ahttps://www\.youtube\.com/oembed}).
      to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: { title: "A video", provider_name: "YouTube" }.to_json)
    login_as seller
  end

  it "keeps an inserted video after saving, in the editor and on the published page" do
    player = "iframe[src^='https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ']"

    visit edit_page_path(seller_page.slug)
    click_on "Insert video"
    fill_in "Video URL", with: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
    within("[role='dialog']") { click_on "Insert" }
    expect(page).to have_selector("[contenteditable] #{player}")
    click_on "Save changes"
    expect(page).to have_button("Save changes", disabled: false)
    wait_until_true { seller_page.reload.content.include?("<iframe") }

    visit edit_page_path(seller_page.slug)
    expect(page).to have_selector("[contenteditable] #{player}")

    visit "#{seller.subdomain_with_protocol}/about"
    expect(page).to have_selector("article #{player}")
    expect(find("article #{player}").rect.height).to be > 100
  end
end
