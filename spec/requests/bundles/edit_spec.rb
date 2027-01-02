# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"
require "shared_examples/creator_dashboard_page"

describe("Bundle edit page", type: :system, js: true) do
  let(:seller) { create(:named_seller) }
  let(:bundle) { create(:product, :bundle, user: seller, price_cents: 200) }
  let!(:asset_preview1) { create(:asset_preview, link: bundle) }
  let!(:asset_preview2) { create(:asset_preview_gif, link: bundle) }

  include_context "with switching account to user as admin for seller"

  it_behaves_like "creator dashboard page", "Products" do
    let(:path) { edit_bundle_product_path(bundle.external_id) }
  end

  it "updates the bundle" do
    visit edit_bundle_product_path(bundle.external_id)

    in_preview { expect(page).to have_section("Bundle") }
    find_field("Name", with: "Bundle").fill_in with: "New bundle"
    in_preview { expect(page).to have_section("New bundle") }

    rich_text_editor_input = find("[aria-label='Description']")
    expect(rich_text_editor_input).to have_text("This is a bundle of products")
    in_preview { expect(page).to have_text("This is a bundle of products") }
    set_rich_text_editor_input rich_text_editor_input, to_text: "This is a new bundle of products"
    in_preview { expect(page).to have_text("This is a new bundle of products") }
    page.attach_file(file_fixture("test.jpg")) do
      click_on "Insert image"
    end
    attach_file file_fixture("test.mp3") do
      click_on "Insert audio"
    end
    expect(page).to have_button("Save changes", disabled: true)
    expect(page).to have_button("Unpublish", disabled: true)
    wait_for_file_embed_to_finish_uploading(name: "test")
    wait_for_ajax
    in_preview { expect(page).to have_selector("img[src*='#{AWS_S3_ENDPOINT}/#{S3_BUCKET}']") }
    in_preview { expect(page).to have_embed(name: "test") }

    find_field("URL", with: "").fill_in with: "bundle"

    in_preview { expect(page).to have_selector("[itemprop='price']", text: "$2") }
    find_field("Amount", with: "2").fill_in with: "1"
    in_preview { expect(page).to have_selector("[itemprop='price']", text: "$2 $1") }

    in_preview { expect(page).to_not have_field("Name a fair price:") }
    expect(page).to have_unchecked_field("Allow customers to pay what they want")
    check "Allow customers to pay what they want"
    in_preview { expect(page).to have_field("Name a fair price:", placeholder: "1+") }
    in_preview { expect(page).to have_selector("[itemprop='price']", text: "$2 $1+") }
    expect(page).to have_field("Minimum amount", with: "1", disabled: true)

    find_field("Suggested amount", with: "").fill_in with: "5"
    in_preview { expect(page).to have_field("Name a fair price:", placeholder: "5+") }

    in_preview { expect(page).to have_selector("img[src*='#{asset_preview1.url}']") }
    within_section "Cover", section_element: :section do
      first("[role='tab'][aria-selected='true']").drag_to first("[role='tab'][aria-selected='false']")
    end
    in_preview { expect(page).to have_selector("img[src*='#{asset_preview2.url}']") }

    in_preview { expect(page).to have_link("I want this!") }
    find_field("Call to action", with: "i_want_this_prompt").find(:option, "Buy this").select_option
    in_preview { expect(page).to have_link("Buy this") }

    find_field("Summary", with: "").fill_in with: "To summarize, I am a bundle."
    in_preview { expect(page).to have_text("To summarize, I am a bundle.") }

    click_on "Add detail"
    within_fieldset "Additional details" do
      inputs = all("input[type='text']")
      inputs[0].fill_in with: "Attribute"
      inputs[1].fill_in with: "Value"
    end
    in_preview { expect(page).to have_text("Attribute Value", normalize_ws: true) }

    in_preview { expect(page).to_not have_text("20 left") }
    check("Limit product sales", unchecked: true)
    fill_in "Maximum number of purchases", with: "20"
    in_preview { expect(page).to have_text("20 left") }

    in_preview { expect(page).to_not have_field("Quantity") }
    check("Allow customers to choose a quantity", unchecked: true)
    in_preview { expect(page).to have_field("Quantity", with: "1") }

    in_preview { expect(page).to_not have_selector("[role='status']") }
    check("Publicly show the number of sales on your product page", unchecked: true)
    in_preview { expect(page).to have_selector("[role='status']", text: "0 sales") }

    check("Mark product as e-publication for VAT purposes", unchecked: true)
    click_on "Save changes"
    expect(page).to have_alert(text: "Changes saved!")

    product_page = window_opened_by { click_on "Open in new tab" }
    bundle.reload
    within_window(product_page) { expect(page.current_url).to eq(bundle.long_url) }

    expect(bundle.name).to eq("New bundle")
    public_file = bundle.alive_public_files.sole
    expect(bundle.description).to include("<p>This is a new bundle of products</p>")
    expect(bundle.description).to include(%{<figure><img src="#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/#{ActiveStorage::Blob.find_by(filename: "test.jpg").key}"><p class="figcaption"></p></figure>})
    expect(bundle.description).to include(%{<public-file-embed id="#{public_file.public_id}"></public-file-embed>})
    expect(bundle.custom_permalink).to eq("bundle")
    expect(bundle.price_cents).to eq(100)
    expect(bundle.customizable_price).to eq(true)
    expect(bundle.suggested_price_cents).to eq(500)
    expect(bundle.display_asset_previews).to eq([asset_preview2, asset_preview1])
    expect(bundle.custom_button_text_option).to eq("buy_this_prompt")
    expect(bundle.custom_summary).to eq("To summarize, I am a bundle.")
    expect(bundle.custom_attributes).to eq([{ "name" => "Attribute", "value" => "Value" }])
    expect(bundle.max_purchase_count).to eq(20)
    expect(bundle.quantity_enabled).to eq(true)
    expect(bundle.should_show_sales_count).to eq(true)
    expect(bundle.is_epublication?).to eq(true)
  end

  it "allows setting and persisting a default discount code" do
    offer_code = create(:offer_code, user: seller, products: [bundle], code: "BUNDLE10", name: "Bundle sale")

    visit edit_bundle_product_path(bundle.external_id)

    expect(page).to have_unchecked_field("Automatically apply discount code")
    check "Automatically apply discount code"
    find_field("Discount code").click
    find("[role='option']", text: "Bundle sale").click
    click_on "Save changes"
    expect(page).to have_alert(text: "Changes saved!")

    expect(bundle.reload.default_offer_code).to eq(offer_code)

    # Reloading the editor shows the saved code, and saving without touching
    # the toggle keeps it set.
    visit edit_bundle_product_path(bundle.external_id)
    expect(page).to have_checked_field("Automatically apply discount code")
    find_field("Name", with: "Bundle").fill_in with: "Renamed bundle"
    click_on "Save changes"
    expect(page).to have_alert(text: "Changes saved!")

    expect(bundle.reload.default_offer_code).to eq(offer_code)

    # Turning the toggle off clears the code.
    visit edit_bundle_product_path(bundle.external_id)
    uncheck "Automatically apply discount code"
    click_on "Save changes"
    expect(page).to have_alert(text: "Changes saved!")

    expect(bundle.reload.default_offer_code).to be_nil
  end

  it "changes the display currency through the editor and only offers supported currencies" do
    visit edit_bundle_product_path(bundle.external_id)

    currency_select = find("select[aria-label='Currency']", visible: :all)
    expect(currency_select).to have_css("option[value='usd']", text: "$", visible: :all)
    expect(currency_select).to have_no_css("option[value='xyz']", visible: :all)

    select "€", from: "Currency", visible: :all
    in_preview { expect(page).to have_selector("[itemprop='price']", text: "€2") }

    click_on "Save changes"
    expect(page).to have_alert(text: "Changes saved!")

    bundle.reload
    expect(bundle.price_currency_type).to eq("eur")
    expect(bundle.price_cents).to eq(200)

    visit edit_bundle_product_path(bundle.external_id)
    expect(page).to have_select("Currency", selected: "€ (Euro)", visible: :all)
    in_preview { expect(page).to have_selector("[itemprop='price']", text: "€2") }
  end

  context "when seller refund is set to false" do
    before do
      seller.update!(refund_policy_enabled: false)
      create(:product_refund_policy, seller:, product: create(:product, user: seller, name: "Other product"))
    end

    it "allows updating the bundle refund policy" do
      visit edit_bundle_product_path(bundle.external_id)

      find_field("Specify a refund policy for this product", unchecked: true).check
      select_disclosure "Copy from other products" do
        select_combo_box_option "Other product"
        click_on "Copy"
      end
      select "7-day money back guarantee", from: "Refund period"
      find_field("Fine print (optional)", with: "This is a product-level refund policy").fill_in with: "I hate being small"
      # The buyer preview opens on the textarea mouse-enter, so put the pointer on the field
      # instead of relying on where the previous interaction left it.
      find_field("Fine print (optional)").hover
      within "[role=dialog]" do
        expect(page).to have_selector("h2", text: "7-day money back guarantee")
        expect(page).to have_text("I hate being small")
      end

      product_page = window_opened_by { click_on "Open in new tab" }
      expect(page).to have_alert(text: "Changes saved!")
      bundle.reload
      within_window(product_page) { expect(page.current_url).to eq(bundle.long_url) }

      expect(bundle.product_refund_policy_enabled?).to eq(true)
      expect(bundle.product_refund_policy.max_refund_period_in_days).to eq(7)
      expect(bundle.product_refund_policy.title).to eq("7-day money back guarantee")
      expect(bundle.product_refund_policy.fine_print).to eq("I hate being small")
    end
  end

  it "updates the covers" do
    visit edit_bundle_product_path(bundle.external_id)

    within_section "Cover", section_element: :section do
      first("[role='tab']").hover
      find("[aria-label='Remove cover']").click
      wait_for_ajax
      first("[role='tab']").hover
      find("[aria-label='Remove cover']").click
      wait_for_ajax
      expect(bundle.reload.display_asset_previews).to be_empty

      vcr_turned_on do
        VCR.use_cassette("Update bundle covers") do
          click_on "Upload images or videos"

          attach_file file_fixture("test.png") do
            select_tab "Computer files"
          end
          wait_for_ajax
          expect(page).to have_selector("img[src*='#{AWS_S3_ENDPOINT}/#{S3_BUCKET}']")
          expect(bundle.reload.display_asset_previews.alive.first.url).to match("#{AWS_S3_ENDPOINT}/#{S3_BUCKET}")

          select_disclosure "Add cover" do
            click_on "Upload images or videos"
            select_tab "External link"
            fill_in "https://", with: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
            click_on "Upload"
          end
          wait_for_ajax
          all("img[src*='#{AWS_S3_ENDPOINT}/#{S3_BUCKET}']").last.hover
          click_on "Show next cover"
          expect(page).to have_selector("iframe[src*='youtube.com']")
          expect(bundle.reload.display_asset_previews.alive.second.url).to match("youtube.com")
        end
      end
    end
  end

  describe "content tab" do
    let!(:versioned_product) { create(:product_with_digital_versions, name: "Versioned product", user: seller, created_at: 1.month.ago) }
    let!(:products) do
      create_list(:product, 10, user: seller, quantity_enabled: true) do |product, i|
        product.update(name: "Product #{i}", created_at: i.days.ago)
      end
    end

    before do
      index_model_records(Link)
    end

    it "updates the bundle products" do
      visit edit_bundle_content_path(bundle.external_id)

      within "[aria-label='Product selector']" do
        check("Product 1", unchecked: true)
      end

      expect(page).to_not have_field("Versioned product")
      fill_in "Search products", with: "Versioned product"
      within "[aria-label='Product selector']" do
        check("Versioned product", unchecked: true)
      end

      within "[aria-label='Bundle products']" do
        within_cart_item "Bundle Product 1" do
          click_on "Remove"
        end
        within_cart_item "Versioned product" do
          expect(page).to have_text("Qty: 1")
          expect(page).to have_text("Version: Untitled 1")

          select_disclosure "Configure" do
            choose "Untitled 2"
            click_on "Apply"
          end

          expect(page).to have_text("Version: Untitled 2")
        end

        within_cart_item "Product 1" do
          expect(page).to have_text("Qty: 1")

          select_disclosure "Configure" do
            fill_in "Quantity", with: 2
            click_on "Apply"
          end

          expect(page).to have_text("Qty: 2")
        end
      end
      select_tab "Product"
      in_preview { expect(page).to have_selector("[itemprop='price']", text: "$4 $2") }
      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")

      bundle.reload
      expect(bundle.bundle_products.first.deleted_at).to_not be_nil
      expect(bundle.bundle_products.second.deleted_at).to be_nil
      expect(bundle.bundle_products.second.position).to eq(0)

      expect(bundle.bundle_products.third.product).to eq(products[1])
      expect(bundle.bundle_products.third.variant).to be_nil
      expect(bundle.bundle_products.third.quantity).to eq(2)
      expect(bundle.bundle_products.third.position).to eq(1)

      expect(bundle.bundle_products.fourth.product).to eq(versioned_product)
      expect(bundle.bundle_products.fourth.variant).to eq(versioned_product.alive_variants.second)
      expect(bundle.bundle_products.fourth.quantity).to eq(1)
      expect(bundle.bundle_products.fourth.position).to eq(2)
    end

    it "saves the order the seller drags the products into" do
      visit edit_bundle_content_path(bundle.external_id)

      within "[aria-label='Bundle products']" do
        expect(all("h4").map(&:text)).to eq(["Bundle Product 1", "Bundle Product 2"])
        first("[aria-grabbed]").drag_to all("[role='listitem']").last
        expect(page).to have_selector("[role='listitem']:first-child", text: "Bundle Product 2")
      end
      in_preview { expect(page).to have_text(/Bundle Product 2.*Bundle Product 1/m) }

      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      expect(bundle.bundle_products.alive.in_order.map { _1.product.name }).to eq(["Bundle Product 2", "Bundle Product 1"])
    end

    it "loads more products when scrolled to the bottom" do
      visit edit_bundle_content_path(bundle.external_id)
      wait_for_ajax
      expect(page).to_not have_selector("[role='progressbar']")
      expect(page).to_not have_field("Product 8")
      scroll_to find_field("Product 7")
      expect(page).to have_field("Product 8")
    end

    it "shows creation date and URL for all products" do
      test_product = create(:product, name: "Test Product", user: seller, created_at: 2.days.ago)

      index_model_records(Link)

      visit edit_bundle_content_path(bundle.external_id)

      fill_in "Search products", with: "Test Product"
      wait_for_ajax

      within "[aria-label='Product selector']" do
        within_cart_item "Test Product" do
          expect(page).to have_text(2.days.ago.strftime("%b %-d, %Y"))
          expect(page).to have_link(href: test_product.long_url)
        end
      end
    end

    it "allows selecting and unselecting all products" do
      visit edit_bundle_content_path(bundle.external_id)
      check "All products", unchecked: true
      expect(page).to have_field("All products", disabled: true)
      wait_for_ajax
      within "[aria-label='Bundle products']" do
        (0..9).each do |i|
          expect(page).to have_section("Product #{i}")
        end
        expect(page).to have_section("Versioned product")
        expect(page).to have_section("Bundle Product 1")
        expect(page).to have_section("Bundle Product 2")
      end
      within "[aria-label='Product selector']" do
        (0..9).each do |i|
          expect(page).to have_section("Product #{i}")
        end
        expect(page).to have_section("Versioned product")
        expect(page).to have_section("Bundle Product 1")
        expect(page).to have_section("Bundle Product 2")
      end
      uncheck "All products", checked: true
      expect(page).to_not have_selector("[aria-label='Bundle products']")

      click_on "Save changes"
      expect(page).to have_alert(text: "Bundles must have at least one product.")
    end

    it "keeps selected products when the seller searches after selecting all" do
      visit edit_bundle_content_path(bundle.external_id)
      check "All products", unchecked: true
      within "[aria-label='Bundle products']" do
        expect(page).to have_section("Product 0")
        expect(page).to have_section("Versioned product")
      end

      fill_in "Search products", with: "Versioned product"
      within "[aria-label='Product selector']" do
        expect(page).to have_section("Versioned product")
        expect(page).not_to have_section("Product 0")
      end
      within "[aria-label='Bundle products']" do
        expect(page).to have_section("Product 0")
        expect(page).to have_section("Versioned product")
      end
    end

    context "when the bundle has no products" do
      let(:empty_bundle) { create(:product, :unpublished, user: seller, is_bundle: true) }

      it "displays a placeholder" do
        visit edit_bundle_content_path(empty_bundle.external_id)
        expect(page).to_not have_selector("[aria-label='Product selector']")
        within_section "Select products", section_element: :section, match: :first do
          expect(page).to have_text("Choose the products you want to include in your bundle")
          click_on "Add products"
        end

        expect(page).to_not have_section("Select products")
        expect(page).to have_selector("[aria-label='Product selector']")

        click_on "Publish and continue"
        expect(page).to have_alert(text: "Bundles must have at least one product.")
      end
    end
  end

  describe "share tab" do
    let!(:three_d) { Taxonomy.find_or_create_by!(slug: "3d") }
    let!(:three_d_modeling) { Taxonomy.find_or_create_by!(slug: "3d-modeling", parent: three_d) }

    it "updates the bundle share settings" do
      visit edit_bundle_share_path(bundle.external_id)

      encoded_url = CGI.escape(bundle.long_url)
      expect(page).to have_link("Share on X", href: "https://twitter.com/intent/tweet?url=#{encoded_url}&text=Buy%20Bundle%20on%20%40Gumroad")
      expect(page).to have_link("Share on Facebook", href: "https://www.facebook.com/sharer/sharer.php?u=#{encoded_url}&quote=Bundle")
      expect(page).to have_button("Copy URL")

      within_fieldset "Category" do
        find(:combo_box, "Category").click
        expect(page).to have_combo_box "Category", expanded: true, with_options: ["3D > 3D Modeling"]
        select_combo_box_option search: "3D > 3D Modeling", from: "Category"
      end

      within_fieldset "Tags" do
        5.times do |index|
          select_combo_box_option search: "Test#{index}", from: "Tags"
          expect(page).to have_button("test#{index}")
        end
        click_on "test2"
        click_on "test3"
        click_on "test4"
      end

      uncheck("Display your product's 1-5 star rating to prospective customers", checked: true)
      check("Hide ratings of included products on this bundle page", checked: false)
      check("This product contains content meant only for adults, including the preview", checked: false)

      expect(page).to have_text "You currently have no sections in your profile to display this"
      expect(page).to have_link "create one here", href: root_url(host: seller.subdomain)

      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      bundle.reload
      expect(bundle.taxonomy.slug).to eq("3d-modeling")
      expect(bundle.tags.size).to eq(2)
      expect(bundle.tags.first.name).to eq("test0")
      expect(bundle.tags.second.name).to eq("test1")
      expect(bundle.display_product_reviews?).to eq(false)
      expect(bundle.hide_bundle_product_reviews?).to eq(true)
      expect(bundle.is_adult?).to eq(true)
      expect(bundle.discover_fee_per_thousand).to eq(100)

      section = create(:seller_profile_products_section, seller:)
      visit edit_bundle_share_path(bundle.external_id)

      within_fieldset "Category" do
        click_on "Clear value"
      end
      # Unfocus input
      find("h2", text: "Gumroad Discover").click

      within_fieldset "Tags" do
        click_on "test0"
      end

      check("Display your product's 1-5 star rating to prospective customers", checked: false)
      uncheck("Hide ratings of included products on this bundle page", checked: true)
      uncheck("This product contains content meant only for adults, including the preview", checked: true)
      check("Unnamed section", checked: false)

      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      bundle.reload
      expect(bundle.taxonomy).to be_nil
      expect(bundle.tags.size).to eq(1)
      expect(bundle.tags.first.name).to eq("test1")
      expect(bundle.display_product_reviews?).to eq(true)
      expect(bundle.hide_bundle_product_reviews?).to eq(false)
      expect(bundle.is_adult?).to eq(false)
      expect(bundle.discover_fee_per_thousand).to eq(100)
      expect(section.reload.shown_products).to include bundle.id

      visit edit_bundle_share_path(bundle.external_id)
      uncheck("Unnamed section", checked: true)
      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      expect(section.reload.shown_products).to_not include bundle.id
    end
  end

  it "allows unpublishing and publishing the bundle" do
    bundle.publish!
    visit edit_bundle_product_path(bundle.external_id)
    click_on "Unpublish"
    expect(page).to have_alert(text: "Unpublished!")
    expect(bundle.reload.purchase_disabled_at).to_not be_nil

    click_on "Save and continue"
    wait_for_ajax
    expect(page.current_path).to eq(edit_bundle_content_path(bundle.external_id))

    select_tab "Share"
    wait_for_ajax
    expect(page).to have_alert(text: "Not yet! You've got to publish your awesome product before you can share it with your audience and the world.")

    select_tab "Product"
    fill_in "Name", with: "New bundle"

    select_tab "Content"
    wait_for_ajax
    click_on "Publish and continue"
    expect(page).to have_alert(text: "Published!")
    bundle.reload
    expect(bundle.purchase_disabled_at).to be_nil
    expect(bundle.name).to eq("New bundle")
    expect(page.current_path).to eq(edit_bundle_share_path(bundle.external_id))

    click_on "Unpublish"
    expect(page).to have_alert(text: "Unpublished!")
    expect(bundle.reload.purchase_disabled_at).to_not be_nil
    expect(page.current_path).to eq(edit_bundle_content_path(bundle.external_id))
  end

  it "removes a file the bundle still carries without touching unsaved edits" do
    file = create(:product_file, link: bundle, display_name: "Retained volume")
    visit edit_bundle_product_path(bundle.external_id)

    find_field("Name", with: "Bundle").fill_in with: "Unsaved name"
    click_on "Remove Retained volume"
    within_modal "Remove this file?" do
      click_on "Remove"
    end

    within find("h2", text: "Files", exact_text: true).ancestor("section") do
      expect(page).to have_text("Removed Retained volume.")
      # The live region is display: contents, which Selenium never reports as visible.
      expect(page).to have_selector("[role=status]", text: "Removed Retained volume.", visible: :all)
    end
    expect(page).not_to have_alert(text: /removed/i)
    expect(page).not_to have_button("Remove Retained volume")
    expect(page).to have_field("Name", with: "Unsaved name")
    expect(file.reload).to be_deleted
    expect(bundle.reload.name).to eq("Bundle")
  end

  it "adds an uploaded file to the bundle's page without a save" do
    Feature.activate_user(:bundle_pages, seller)
    visit edit_bundle_content_path(bundle.external_id)
    in_preview { expect(page).to have_section("Library") }

    attach_file("Upload files", file_fixture("test.pdf"), visible: false)

    expect(page).to have_button("Remove test", wait: 45)
    in_preview do
      expect(page).to have_section("Bundle")
      expect(page).to have_selector("[aria-label=Files] [role=listitem]", text: "test")
      expect(page).to have_text("Products in this bundle")
    end
    expect(bundle.reload.alive_product_files.map(&:display_name)).to eq(["test"])
  end

  context "product is not a bundle" do
    let(:product) { create(:product, user: seller) }

    it "converts the product to a bundle on save" do
      visit edit_bundle_product_path(product.external_id)

      expect(page).to have_alert(text: "Select products and save your changes to finish converting this product to a bundle.")

      select_tab "Content"
      click_on "Add products"

      check "Bundle Product 1"

      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")

      product.reload
      expect(product.is_bundle).to eq(true)
      expect(product.native_type).to eq(Link::NATIVE_TYPE_BUNDLE)
      expect(product.bundle_products.map(&:product)).to eq([bundle.bundle_products.first.product])
    end
  end

  context "bundle has purchases with outdated content" do
    before do
      create(:purchase, link: bundle, is_bundle_purchase: true)
      bundle.update!(has_outdated_purchases: true)
    end

    it "asks for confirmation before including customers from before the bundle" do
      create(:purchase, link: bundle, created_at: 1.year.ago)

      visit edit_bundle_content_path(bundle.external_id)
      check "Also include customers who bought this product before it became a bundle"
      click_on "Yes, update"

      within_modal "Give earlier customers access?" do
        expect(page).to have_text("This can't be undone.")
        expect(page).to have_text("When you update customers' access in the future, they'll be included.")
        click_on "Yes, give access"
      end
      expect(page).to have_alert(text: "We're giving your customers access. Until we finish, this page may still ask you to update. Check back later for anyone we couldn't include.")
      expect(UpdateBundlePurchasesContentJob).to have_enqueued_sidekiq_job(bundle.id, true)
    end

    it "leaves customers from before the bundle out by default" do
      create(:purchase, link: bundle, created_at: 1.year.ago)

      visit edit_bundle_content_path(bundle.external_id)
      expect(page).to have_unchecked_field("Also include customers who bought this product before it became a bundle")
      click_on "Yes, update"

      expect(page).to have_alert(text: "Queued an update to the content of all outdated purchases.")
      expect(UpdateBundlePurchasesContentJob).to have_enqueued_sidekiq_job(bundle.id, false)
    end

    it "names the earlier customers the last update skipped, says why and what to do" do
      skipped = create(:purchase, link: bundle, created_at: 1.year.ago, email: "skipped@example.com")
      Bundle::SkippedPurchases.new(bundle).replace("shipping" => [skipped.id])

      visit edit_bundle_content_path(bundle.external_id)

      expect(page).to have_text("1 earlier customer didn't get the bundle's products")
      expect(page).to have_text("No shipping address: skipped@example.com")
      expect(page).to have_text("remove any product that needs a shipping address, save your changes, and update again")
      expect(page).to have_link("skipped@example.com", href: customer_sale_path(skipped.external_id))

      collaborator = create(:collaborator, seller: bundle.user, products: [bundle]).affiliate_user
      login_as collaborator
      visit edit_bundle_content_path(bundle.external_id)

      expect(page).to have_text("1 earlier customer didn't get the bundle's products")
      expect(page).to have_text("The seller can see who and why on this page.")
      expect(page).not_to have_text("skipped@example.com")
    end

    it "shows a notice from which the seller can update the purchases" do
      visit edit_bundle_content_path(bundle.external_id)
      expect(page).to have_text("Some of your customers don't have access to the latest content in your bundle.")
      expect(page).to have_text("Would you like to give them access and send them an email notification?")
      expect(page).not_to have_text("before it became a bundle")

      click_on "Yes, update"
      expect(page).to have_alert(text: "Queued an update to the content of all outdated purchases.")

      expect(page).to_not have_text("Some of your customers don't have access to the latest content in your bundle.")

      expect(UpdateBundlePurchasesContentJob).to have_enqueued_sidekiq_job(bundle.id, false)
    end
  end

  it "shows marketing status" do
    bundle.update!(price_cents: 100)
    create(:audience_member, seller:, purchases: [{}])
    visit edit_bundle_share_path(bundle.external_id)
    original_window = page.current_window

    expect(page).to have_text("Your product bundle is ready. Would you like to send an email about this offer to existing customers?")
    expect(page).to have_radio_button("Customers who have purchased at least one product in the bundle", checked: true)
    expect(page).to have_radio_button("All customers", unchecked: true)

    within_window(window_opened_by { click_on "Draft and send" }) do
      expect(page).to have_field("Title", with: "Introducing Bundle")
      within "[aria-label='Email message']" do
        expect(page).to have_text("Hey there,")
        expect(page).to have_text("I've put together a bundle of my products that I think you'll love.")
        expect(page).to have_text("Bundle")
        expect(page).to have_text("$2 $1")
        expect(page).to have_text("Included in this bundle")
        within "ul" do
          expect(page).to have_link("Bundle Product 1", href: short_link_url(bundle.bundle_products.first.product.unique_permalink, host: DOMAIN))
          expect(page).to have_link("Bundle Product 2", href: short_link_url(bundle.bundle_products.second.product.unique_permalink, host: DOMAIN))
        end
        expect(page).to have_link("Get your bundle", href: short_link_url(bundle.unique_permalink, host: DOMAIN))
        expect(page).to have_text("Thanks for your support!")
      end
      expect(page).to have_radio_button("Everyone", unchecked: true)
      expect(page).to have_radio_button("Customers only", checked: true)
      find(:combo_box, "Bought").click
      within(:fieldset, "Bought") do
        expect(page).to have_button("Bundle Product 1")
        expect(page).to have_button("Bundle Product 2")
        expect(page).to have_combo_box "Bought", options: ["Bundle"]
      end
      find(:combo_box, "Has not yet bought").click
      within(:fieldset, "Has not yet bought") do
        expect(page).to_not have_button("Bundle Product 1")
        expect(page).to_not have_button("Bundle Product 2")
        expect(page).to have_combo_box "Has not yet bought", options: ["Bundle Product 1", "Bundle Product 2", "Bundle"]
      end
    end

    page.switch_to_window(original_window)

    choose "All customers"

    within_window(window_opened_by { click_on "Draft and send" }) do
      expect(page).to have_radio_button("Everyone", unchecked: true)
      expect(page).to have_radio_button("Customers only", checked: true)
      find(:combo_box, "Bought").click
      within(:fieldset, "Bought") do
        expect(page).to_not have_button("Bundle Product 1")
        expect(page).to_not have_button("Bundle Product 2")
        expect(page).to have_combo_box "Bought", options: ["Bundle Product 1", "Bundle Product 2", "Bundle"]
      end
      send_keys :escape
      find(:combo_box, "Has not yet bought").click
      find(:combo_box, "Has not yet bought").click
      within(:fieldset, "Has not yet bought") do
        expect(page).to_not have_button("Bundle Product 1")
        expect(page).to_not have_button("Bundle Product 2")
        expect(page).to have_combo_box "Has not yet bought", options: ["Bundle Product 1", "Bundle Product 2", "Bundle"]
      end
    end
  end
end
