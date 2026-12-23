# frozen_string_literal: true

require "spec_helper"

describe "Posting a launch on Instagram", type: :system, js: true do
  let(:seller) { create(:named_seller) }
  let(:product) { create(:product, user: seller, name: "Gumstein Letters") }
  let(:graph) { "#{Marketing::InstagramApi::GRAPH_URL}/#{INSTAGRAM_API_VERSION}" }

  before do
    create(:user_instagram_identity, user: seller, instagram_user_id: "1784", handle: "edgar", access_token: "ig-token")
    create(:asset_preview, link: product)
    create(:marketing_holdout_assignment, user: seller, marketing_holdout: false)
    Feature.activate_user(:auto_marketing, seller)
    Feature.activate_user(:marketing_instagram_posting, seller)
    allow_any_instance_of(User).to receive(:sales_cents_total).and_return(0)
    allow_any_instance_of(Marketing::InstagramImage).to receive(:url).and_return("https://cdn.example.com/cover.jpg")

    stub_graph(:post, "1784/media", id: "container-1")
    stub_graph(:get, "container-1?fields=status_code", status_code: "FINISHED")
    stub_graph(:get, "media-9?fields=permalink", permalink: "https://www.instagram.com/p/abc/")
    login_as(seller)
  end

  def stub_graph(method, path, **body)
    WebMock.stub_request(method, "#{graph}/#{path}")
           .to_return(status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" })
  end

  def open_composer
    visit "/products/#{product.unique_permalink}/edit/share"
    choose "Instagram", allow_label_click: true
  end

  def review_and_post
    click_on "Post on Instagram"
    within_modal "Post on Instagram?" do
      expect(page).to have_text("@edgar")
      expect(page).to have_image("Cover image this post will use")
      click_on "Post now"
    end
    expect(page).to_not have_modal
  end

  it "keeps the published post after a reload until the seller asks to post again" do
    publish = stub_graph(:post, "1784/media_publish", id: "media-9")
    open_composer
    review_and_post
    expect(page).to have_link("View post on Instagram", href: "https://www.instagram.com/p/abc/")

    open_composer
    expect(page).to have_link("View post on Instagram", href: "https://www.instagram.com/p/abc/")
    expect(page).to have_no_button("Post on Instagram")

    click_on "Post again"
    expect(page).to have_button("Post on Instagram")
    expect(publish).to have_been_requested.once
  end

  it "keeps the unconfirmed warning after a reload" do
    WebMock.stub_request(:post, "#{graph}/1784/media_publish").to_timeout
    open_composer
    review_and_post
    expect(page).to have_text("We couldn't confirm whether this post went through.")

    open_composer
    expect(page).to have_text("We couldn't confirm whether this post went through.")
    expect(page).to have_no_button("Post on Instagram")
  end

  it "shows the result of a post in progress when the seller checks again" do
    action = create(:marketing_action, user: seller, link: product, channel: "instagram", status: "queued", queued_at: Time.current)
    open_composer
    expect(page).to have_text("Your post is on its way to Instagram.")

    action.update!(status: "posted", external_url: "https://www.instagram.com/p/abc/")
    click_on "Check again"

    expect(page).to have_link("View post on Instagram", href: "https://www.instagram.com/p/abc/")
  end
end
