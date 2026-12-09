# frozen_string_literal: true

require "spec_helper"

describe("Library Scenario", type: :system, js: true) do
  include ManageSubscriptionHelpers

  before :each do
    @user = create(:named_user)
    login_as @user
    allow_any_instance_of(Aws::S3::Object).to receive(:content_length).and_return(1_000_000)
  end

  def expect_to_show_purchases_in_order(purchases)
    purchases.each_with_index do |purchase, index|
      variants = purchase.variant_attributes&.map(&:name)&.join(", ")
      expect(page).to have_selector("article:nth-of-type(#{index + 1})", text: "#{purchase.link.name}#{variants.present? ? " - #{variants}" : ""}")
    end
  end

  context "membership purchases" do
    let(:product) do
      create(:membership_product, block_access_after_membership_cancellation: true,
                                  product_files: [create(:product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachment/pencil.png"),
                                                  create(:product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachment/pen.png")])
    end
    let!(:purchase1) do
      create(:membership_purchase, created_at: 1.month.ago, link: product, purchaser: @user).tap { _1.create_url_redirect! }
    end
    let!(:purchase2) do
      create(:membership_purchase, link: product, purchaser: @user).tap { _1.create_url_redirect! }
    end
    let!(:purchase3) do
      create(:membership_purchase, link: product, purchaser: @user).tap do
        _1.create_url_redirect!
        _1.subscription.update!(cancelled_at: 1.day.ago)
      end
    end

    it "shows all live subscription purchases" do
      Link.import(refresh: true, force: true)

      visit "/library"

      expect(page).to have_product_card(product, count: 2)
      expect(page).to have_link(href: purchase1.url_redirect.download_page_url)
      expect(page).to have_link(href: purchase2.url_redirect.download_page_url)
      expect(page).not_to have_link(href: purchase3.url_redirect.download_page_url)
    end
  end

  it "shows preorders purchases" do
    link = create(:product_with_video_file, price_cents: 600, is_in_preorder_state: true, name: "preorder link")
    Link.import(refresh: true, force: true)
    preorder_link = create(:preorder_link,
                           link:,
                           release_at: 2.days.from_now)
    good_card = build(:chargeable)
    preorder = create(:preorder, preorder_link_id: preorder_link.id, seller_id: link.user.id)
    create(:purchase, purchaser: @user,
                      link: preorder_link.link,
                      chargeable: good_card,
                      purchase_state: "in_progress",
                      preorder_id: preorder.id,
                      is_preorder_authorization: true)
    preorder.authorize!
    preorder.mark_authorization_successful!
    visit "/library"
    expect(page).to have_product_card(link)
  end

  describe "Product thumbnails", :sidekiq_inline do
    it "displays product thumbnail instead of previews" do
      creator = create(:user)
      product = create(:product, user: creator)
      create(:purchase, link: product, purchaser: @user)

      create(:thumbnail, product:)
      product.reload

      index_model_records(Link)

      visit "/library"

      within find_product_card(product) do
        expect(find("figure")).to have_image(src: product.thumbnail.url)
      end
    end

    context "when asset preview dimensions are nil" do
      let(:product) { create(:product) }
      let!(:asset_preview) { create(:asset_preview, link: product) }
      let!(:purchase) { create(:purchase, link: product, purchaser: @user) }

      it "displays the purchased product card" do
        allow_any_instance_of(AssetPreview).to receive(:width).and_return(nil)
        allow_any_instance_of(AssetPreview).to receive(:height).and_return(nil)

        visit "/library"

        expect(page).to have_product_card(product)
      end
    end
  end

  it "links a refunded subscription purchase to its paid renewal" do
    seller = create(:user)
    product = create(:membership_product, name: "Membership archive", user: seller)
    create(:product_file, link: product)
    subscription = create(:subscription, user: @user, link: product, created_at: 3.days.ago)
    purchase = create(
      :purchase,
      link: product,
      subscription:,
      is_original_subscription_purchase: true,
      created_at: 3.days.ago,
      succeeded_at: 3.days.ago,
      purchaser: @user,
      email: @user.email
    )
    purchase.create_url_redirect!
    renewal = create(
      :purchase,
      link: product,
      subscription:,
      is_original_subscription_purchase: false,
      succeeded_at: 1.day.ago,
      purchaser: @user,
      email: @user.email
    )
    renewal.create_url_redirect!
    purchase.update!(stripe_refunded: true)
    Link.import(refresh: true, force: true)

    visit "/library"

    expect(page).to have_product_card(product)
    within find_product_card(product) do
      expect(page).to have_link(href: renewal.url_redirect.download_page_url)
      expect(page).not_to have_link(href: purchase.url_redirect.download_page_url)
      find("a[href='#{renewal.url_redirect.download_page_url}']").click
    end
    expect(page).to have_current_path(renewal.url_redirect.download_page_url)
  end

  it "shows subscriptions where the subscription plan has been upgraded" do
    setup_subscription(with_product_files: true)

    travel_to(@originally_subscribed_at + 1.month) do
      params = {
        price_id: @yearly_product_price.external_id,
        variants: [@original_tier.external_id],
        use_existing_card: true,
        perceived_price_cents: @original_tier_yearly_price.price_cents,
        perceived_upgrade_price_cents: @original_tier_yearly_upgrade_cost_after_one_month,
      }

      result =
        Subscription::UpdaterService.new(subscription: @subscription,
                                         gumroad_guid: "abc123",
                                         params:,
                                         logged_in_user: @user,
                                         remote_ip: "1.1.1.1").perform
      expect(result[:success]).to eq true

      login_as @user
      visit "/library"
      expect(page).to have_product_card(@product)
    end
  end

  it "allows archiving purchases" do
    purchase = create(:purchase, purchaser: @user)
    Link.import(refresh: true, force: true)

    # The library shows this purchase
    visit "/library"
    expect(page).to have_product_card(purchase.link)

    # Archive the purchase, which disappears from the library
    visit "/library"
    find_product_card(purchase.link).hover
    within find_product_card(purchase.link) do
      find_and_click('[aria-label="Open product action menu"]')
    end
    click_on "Archive"

    expect(page).to_not have_product_card(purchase.link)
  end

  it "allows unarchiving purchases" do
    purchase = create(:purchase, purchaser: @user, is_archived: true)
    Link.import(refresh: true, force: true)

    visit "/library?show_archived_only=true"
    expect(page).to have_product_card(purchase.link)

    # Unarchive the purchase, which disappears from the archives
    find_product_card(purchase.link).hover
    within find_product_card(purchase.link) do
      find_and_click('[aria-label="Open product action menu"]')
    end
    click_on "Unarchive"

    expect(page).to have_current_path("/library?sort=recently_updated")

    # Purchase appears again in the library
    visit "/library"
    expect(page).to have_product_card(purchase.link)
  end

  describe "Subscriptions tab" do
    # Checkout makes the purchaser the subscription's owner; the membership_purchase factory doesn't.
    def owned_membership(name, **attributes)
      product = create(:membership_product, name:)
      create(:membership_purchase, link: product, purchaser: @user, subscription: create(:subscription, link: product, user: @user), **attributes)
        .tap(&:create_url_redirect!)
    end

    def buyer_date(time)
      time.in_time_zone(@user.timezone).to_fs(:formatted_date_abbrev_month)
    end

    it "lists every ongoing subscription, including archived and removed ones, with its status and a Manage link" do
      active = owned_membership("Monthly membership")
      archived = owned_membership("Archived membership", is_archived: true)
      removed = owned_membership("Removed membership", is_deleted_by_buyer: true)
      ended = owned_membership("Ended membership").tap { _1.subscription.update!(ended_at: 1.day.ago) }
      installment = create(:installment_plan_purchase, purchaser: @user, link: create(:product, :with_installment_plan, name: "Course installments")).tap(&:create_url_redirect!)
      one_off = create(:purchase, purchaser: @user, link: create(:product, name: "One-off product"))
      Link.import(refresh: true, force: true)

      visit "/library"
      expect(page).to have_product_card(active.link)
      expect(page).to have_product_card(one_off.link)
      expect(page).to_not have_product_card(archived.link)
      expect(page).to_not have_product_card(removed.link)

      click_on "Subscriptions"

      expect(page).to have_selector("[role='tab'][aria-selected='true']", text: "Subscriptions")
      expect(page).to have_product_card(count: 4)
      [active, archived, removed, installment].each { expect(page).to have_product_card(_1.link) }
      expect(page).to_not have_product_card(one_off.link)
      expect(page).to_not have_product_card(ended.link)
      expect(page).to_not have_text("archived purchase")
      expect(page).to_not have_selector("[aria-label='Open product action menu']")
      within(find_product_card(active.link)) { expect(page).to have_text("Renews on #{buyer_date(active.subscription.end_time_of_subscription)}") }
      within(find_product_card(installment.link)) do
        expect(page).to have_text("Installment plan · 1 of 3 paid · Next payment on #{buyer_date(installment.subscription.end_time_of_subscription)}")
      end

      click_on "Manage membership for Removed membership"

      expect(page).to have_current_path("/subscriptions/#{removed.subscription.external_id}/manage")
      expect(page).to have_selector("h2", text: "Removed membership")
      expect(page).to have_button("Cancel membership")
    end

    it "keeps a paid-off installment plan listed without a Manage link, while an unfinished one opens its manage page" do
      unfinished = create(:installment_plan_purchase, purchaser: @user, link: create(:product, :with_installment_plan, name: "Unfinished course")).tap(&:create_url_redirect!)
      completed = create(:installment_plan_purchase, purchaser: @user, link: create(:product, :with_installment_plan, name: "Completed course")).tap(&:create_url_redirect!)
      2.times do
        create(:membership_purchase, link: completed.link, subscription: completed.subscription, purchaser: @user, is_original_subscription_purchase: false, is_installment_payment: true)
      end
      Link.import(refresh: true, force: true)

      visit "/library?subscriptions_only=true"

      within(find_product_card(completed.link)) do
        expect(page).to have_text("Installment plan · Paid in full")
        expect(page).to have_link("Completed course", href: completed.url_redirect.download_page_url)
        expect(page).to have_no_link(text: /\AManage /)
        expect(page).to_not have_selector("[aria-label='Open product action menu']")
      end

      click_on "Manage installment plan for Unfinished course"

      expect(page).to have_current_path("/subscriptions/#{unfinished.subscription.external_id}/manage")
      expect(page).to have_selector("h2", text: "Unfinished course")
    end

    it "gives Manage a target at least 24px tall, so a click just above or below its text manages instead of downloading" do
      min_target_size = 24 # WCAG 2.2 SC 2.5.8, CSS px
      membership = owned_membership("Held membership")
      Link.import(refresh: true, force: true)

      [:above, :below].each do |side|
        visit "/library?subscriptions_only=true"
        within(find_product_card(membership.link)) { expect(page).to have_link("Held membership", href: membership.url_redirect.download_page_url) }
        manage = find_link("Manage membership for Held membership")
        page.scroll_to(manage, align: :center)
        box = manage.evaluate_script("(({ left, top, width, height }) => ({ left, top, width, height }))(this.getBoundingClientRect())")
        line_height = manage.evaluate_script("parseFloat(getComputedStyle(this).lineHeight)")
        expect(box["height"]).to be >= min_target_size
        expect(box["width"]).to be >= min_target_size

        # Inside the 24px target but outside the text line, where the card's download link sits behind.
        # Rounding away from the centre keeps the point at least 1px off the text despite subpixel layout.
        offset = min_target_size / 2 - 1
        expect(offset).to be > line_height / 2
        center_y = box["top"] + box["height"] / 2
        y = side == :above ? (center_y - offset).floor : (center_y + offset).ceil
        page.driver.browser.action.move_to_location((box["left"] + box["width"] / 2).round, y).click.perform

        expect(page).to have_current_path("/subscriptions/#{membership.subscription.external_id}/manage")
      end
    end

    it "lists a guest checkout once claimed with its purchase email, and sends Manage through the emailed sign-in link" do
      product = create(:membership_product, name: "Guest membership")
      guest = create(:membership_purchase, link: product, purchaser: nil, email: "guest-checkout@example.com", subscription: create(:subscription, link: product, user: nil))
      guest.create_url_redirect!
      Link.import(refresh: true, force: true)

      visit "/library?subscriptions_only=true"
      expect(page).to have_text("You don't have any active subscriptions.")

      visit "/r/#{guest.url_redirect.token}/check_purchaser"
      fill_in "Email address used to purchase this product:", with: "guest-checkout@example.com"
      click_on "Change purchase"
      expect(page).to_not have_current_path(%r{/check_purchaser})
      expect(guest.reload.purchaser).to eq(@user)

      visit "/library?subscriptions_only=true"
      within(find_product_card(product)) { expect(page).to have_text("Renews on #{buyer_date(guest.subscription.end_time_of_subscription)}") }
      click_on "Manage membership for Guest membership"

      # No account owns this subscription yet, so the manage page asks for the emailed link instead of opening.
      expect(page).to have_current_path("/subscriptions/#{guest.subscription.external_id}/magic_link/new")
    end

    it "keeps a subscription the buyer still pays for on the tab after its purchases move to another account" do
      paid = owned_membership("Transferred membership")
      paid.update!(email: @user.email)
      @user.transfer_purchases!(new_email: create(:user, email: "new-holder@example.com").email)
      Link.import(refresh: true, force: true)

      visit "/library"
      expect(page).to_not have_product_card(paid.link)

      visit "/library?subscriptions_only=true"
      within(find_product_card(paid.link)) do
        expect(page).to have_text("Renews on #{buyer_date(paid.subscription.end_time_of_subscription)}")
        expect(page).to_not have_selector("a[href*='/d/']")
      end
      click_on "Manage membership for Transferred membership - Untitled"

      expect(page).to have_current_path("/subscriptions/#{paid.subscription.external_id}/manage")
      expect(page).to have_selector("h2", text: "Transferred membership")
    end

    it "lists an installment plan still billed after its original payment is charged back, without its download" do
      allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform)
        .and_return(File.read(Rails.root.join("spec", "support", "fixtures", "test-small.jpg")))
      plan = create(:installment_plan_purchase, purchaser: @user, email: @user.email, stripe_transaction_id: "ch_plan_original",
                                                link: create(:product, :with_installment_plan, name: "Disputed course")).tap(&:create_url_redirect!)
      create(:membership_purchase, link: plan.link, subscription: plan.subscription, purchaser: @user, is_original_subscription_purchase: false, is_installment_payment: true)
      Purchase.handle_charge_event(build(:charge_event_dispute_formalized, charge_id: plan.stripe_transaction_id))
      Link.import(refresh: true, force: true)

      visit "/library"
      expect(page).to_not have_product_card(plan.link)

      visit "/library?subscriptions_only=true"
      expect(page).to have_product_card(plan.link)
      within(find_product_card(plan.link)) do
        expect(page).to have_text("Installment plan · 1 payment remaining · Final payment on #{buyer_date(plan.subscription.reload.end_time_of_subscription)}")
        expect(page).to_not have_selector("a[href*='/d/']")
      end
      click_on "Manage installment plan for Disputed course"

      expect(page).to have_current_path("/subscriptions/#{plan.subscription.external_id}/manage")
    end

    it "keeps every subscription listed when an old URL carries archive or bundle filters" do
      active = owned_membership("Monthly membership")
      archived = owned_membership("Archived membership", is_archived: true)
      Link.import(refresh: true, force: true)

      visit "/library?subscriptions_only=true&show_archived_only=true&bundles=stale-bundle"

      expect(page).to have_product_card(count: 2)
      [active, archived].each { expect(page).to have_product_card(_1.link) }
      expect(page).to_not have_text("Download everything included in")
      expect(page).to_not have_text("No products found")
    end
  end

  describe "tab strip overflow" do
    # Which edges carry a mark, whether a tap on a mark reaches the mark itself, and which tabs are
    # fully inside the strip. The marks are buttons drawn over the row's own edge, named for the side
    # they scroll to, so the side comes from that name and not from where the mark sits.
    def strip_state
      page.evaluate_script(<<~JS)
        (() => {
          const list = document.querySelector('header [role="tablist"]');
          const listRect = list.getBoundingClientRect();
          return {
            scrollLeft: list.scrollLeft,
            marks: Array.from(list.parentElement.querySelectorAll('button[aria-label^="Scroll tabs"]')).map((mark) => {
              const rect = mark.getBoundingClientRect();
              const tapped = document.elementFromPoint((rect.left + rect.right) / 2, (rect.top + rect.bottom) / 2);
              const side = mark.getAttribute("aria-label") === "Scroll tabs left" ? "start" : "end";
              return { side, onScreen: rect.width > 0 && rect.left >= 0 && rect.right <= innerWidth, acceptsTap: mark.contains(tapped) };
            }),
            shown: Array.from(list.querySelectorAll('[role="tab"]'))
              .filter((tab) => {
                const rect = tab.getBoundingClientRect();
                return rect.left >= listRect.left - 1 && rect.right <= listRect.right + 1;
              })
              .map((tab) => tab.textContent),
          };
        })()
      JS
    end

    def expect_edge_marks(*sides)
      page.document.synchronize do
        marks = strip_state["marks"]
        raise Capybara::ExpectationNotMet, "edge marks #{marks.inspect}, expected #{sides.inspect}" unless marks.map { _1["side"] } == sides
      end
      expect(strip_state["marks"]).to all(include("onScreen" => true, "acceptsTap" => true))
    end

    it "marks the edge that still has tabs past it as a phone scrolls through to Following and Reviews", :mobile_view do
      # The headless mobile driver has no device emulation, only an 800px window.
      page.current_window.resize_to(375, 812)
      visit library_path(subscriptions_only: true)

      expect(strip_state["shown"]).to eq(["Purchases", "Subscriptions", "Saved"])
      expect_edge_marks("end")

      find("[role=tab]", text: "Saved").send_keys(:tab, :tab)
      expect(page.active_element.text).to eq("Reviews")
      expect(strip_state["shown"]).to include("Reviews")
      expect_edge_marks("start")

      page.active_element.send_keys(:enter)
      expect(page).to have_current_path(reviews_path)
      expect(page).to have_selector("[role='tab'][aria-selected='true']", text: "Reviews")
      expect_edge_marks("start")

      click_on "Following"
      expect(page).to have_current_path(wishlists_following_index_path)
      expect(page).to have_selector("[role='tab'][aria-selected='true']", text: "Following")
      expect_edge_marks("start", "end")
    end

    it "shows no marks when every tab fits and adds one when the window narrows" do
      visit library_path(subscriptions_only: true)

      expect(strip_state["shown"]).to eq(["Purchases", "Subscriptions", "Saved", "Following", "Reviews"])
      expect_edge_marks

      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: 375, height: 812, deviceScaleFactor: 1, mobile: false)
      expect_edge_marks("end")

      # The mark is the control, not decoration: a press moves the row towards that edge. The scroll
      # is smooth, so wait for it to land rather than reading the offset on the same tick.
      find("button[aria-label='Scroll tabs right']").click
      page.document.synchronize { raise Capybara::ExpectationNotMet, "row did not move" unless strip_state["scrollLeft"] > 0 }
    ensure
      page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
    end
  end

  it "manages archived purchases banner and interactions" do
    product1 = create(:product, name: "Product 1")
    product2 = create(:product, name: "Product 2")
    product3 = create(:product, name: "Product 3")

    purchase1 = create(:purchase, purchaser: @user, link: product1)
    purchase2 = create(:purchase, purchaser: @user, link: product2)
    purchase3 = create(:purchase, purchaser: @user, link: product3, is_archived: true)
    Link.import(refresh: true, force: true)

    visit "/library"

    expect(page).to have_product_card(purchase1.link)
    expect(page).to have_product_card(purchase2.link)
    expect(page).to_not have_product_card(purchase3.link)
    expect(page).to have_status(text: "You have 1 archived purchase. Click here to view")

    within find_product_card(purchase1.link) do
      find_and_click('[aria-label="Open product action menu"]')
    end
    click_on "Archive"

    expect(page).to have_status(text: "You have 2 archived purchases. Click here to view")

    click_on "Click here to view"
    expect(page).to have_current_path(/show_archived_only=true/)
    expect(page).to have_checked_field("Show archived only")

    expect(page).to have_product_card(purchase1.link)
    expect(page).to have_product_card(purchase3.link)
    expect(page).to_not have_product_card(purchase2.link)
    expect(page).to_not have_status(text: "You have 2 archived purchases. Click here to view")

    within find_product_card(purchase1.link) do
      find_and_click('[aria-label="Open product action menu"]')
    end
    click_on "Unarchive"

    expect(page).to have_current_path("/library?sort=recently_updated&show_archived_only=true")
    expect(page).to have_product_card(purchase3.link)
    expect(page).to_not have_product_card(purchase1.link)

    visit "/library"
    expect(page).to have_product_card(purchase1.link)
    expect(page).to have_product_card(purchase2.link)
    expect(page).to have_status(text: "You have 1 archived purchase. Click here to view")

    find_product_card(purchase2.link).hover
    within find_product_card(purchase2.link) do
      find_and_click('[aria-label="Open product action menu"]')
    end
    click_on "Archive"

    find_product_card(purchase1.link).hover
    within find_product_card(purchase1.link) do
      find_and_click('[aria-label="Open product action menu"]')
    end
    click_on "Archive"

    expect(page).to_not have_status(text: "You have 3 archived purchases. Click here to view")

    click_on "See archive"

    find_product_card(purchase3.link).hover
    within find_product_card(purchase3.link) do
      find_and_click('[aria-label="Open product action menu"]')
    end
    click_on "Unarchive"
    wait_for_ajax

    expect(page).to have_current_path("/library?sort=recently_updated&show_archived_only=true")

    visit "/library"
    wait_for_ajax
    expect(page).to have_product_card(purchase3.link)
    expect(page).to have_status(text: "You have 2 archived purchases. Click here to view")
  end

  it "lists the same product several times if purchased several times" do
    products = create_list(:product, 2, name: "MyProduct")
    category = create(:variant_category, link: products[0])
    variant_1 = create(:variant, variant_category: category, name: "VariantOne")
    variant_2 = create(:variant, variant_category: category, name: "VariantTwo")
    index_model_records(Link)

    purchase_1 = create(:purchase, link: products[0], created_at: 50.minutes.ago, purchaser: @user, variant_attributes: [variant_1])
    purchase_2 = create(:purchase, link: products[1], created_at: 40.minutes.ago, purchaser: @user)
    purchase_3 = create(:purchase, link: products[0], created_at: 30.minutes.ago, purchaser: @user, variant_attributes: [variant_2])

    visit library_path(sort: "purchase_date")
    expect(page).to have_product_card(count: 3)
    expect_to_show_purchases_in_order([purchase_3, purchase_2, purchase_1])
  end

  describe "preview image gallery" do
    let(:product) { create(:product, name: "Gallery product") }
    let!(:square_preview) { create(:asset_preview_jpg, link: product) }
    let!(:wide_preview) { create(:asset_preview, link: product) }
    let!(:purchase) { create(:purchase, link: product, purchaser: @user).tap(&:create_url_redirect!) }
    let(:gallery_button) { "View 2 images for Gallery product" }

    before { index_model_records(Link) }

    # Each key starts a smooth scroll, so wait for the track to land on the selected panel before the next key:
    # overlapping scrolls can be misread by the carousel's debounced scroll handler and move the selection back.
    def expect_selected_cover(number)
      expect(page).to have_selector("[role=dialog] [role=tab][aria-selected=true][aria-label='Show cover #{number}']")
      tolerance_px = 2
      page.document.synchronize do
        distance = page.evaluate_script(<<~JS)
          (() => {
            const panel = document.querySelectorAll('[role="dialog"] [role="tabpanel"]')[#{number - 1}];
            return Math.abs(panel.parentElement.scrollLeft - panel.offsetLeft);
          })()
        JS
        raise Capybara::ExpectationNotMet, "carousel is #{distance}px from cover #{number}" if distance > tolerance_px
      end
    end

    shared_examples "a gallery that leaves the card's actions intact" do
      it "opens the current images in place, steps through them by keyboard, and returns focus to the card" do
        visit library_path
        library_url = page.current_url
        card = find_product_card(product)
        expect(card).to have_link("Gallery product", href: purchase.url_redirect.download_page_url)

        card.click_button(gallery_button)
        within("[role=dialog]", text: "Gallery product") do
          panels = all("[role=tabpanel]", count: 2)
          [square_preview, wide_preview].zip(panels).each do |preview, panel|
            expect(panel.find("img", visible: :all)[:src]).to be_in([preview.url, preview.url(style: :original)])
          end
        end
        expect(page).to have_current_path(library_url, url: true)

        expect_selected_cover(1)
        find("[role=dialog] [role=tab][aria-selected=true]").send_keys(:right)
        expect_selected_cover(2)
        page.active_element.send_keys(:home)
        expect_selected_cover(1)
        page.active_element.send_keys(:end)
        expect_selected_cover(2)

        page.active_element.send_keys(:escape)
        expect(page).not_to have_selector("[role=dialog]")
        # Radix restores focus in a timeout after the dialog unmounts, so wait for it.
        expect(page).to have_selector("button[aria-label='#{gallery_button}']:focus")

        card.find("[aria-label='Open product action menu']").click
        expect(page).to have_selector("[role=menuitem]", text: "Archive")
        expect(page).to have_selector("[role=menuitem]", text: "Remove from library")
        page.active_element.send_keys(:escape)
        expect(page).not_to have_selector("[role=menu]")

        card.click_link("Gallery product")
        expect(page).to have_current_path(purchase.url_redirect.download_page_url, url: true)
      end
    end

    context "on desktop" do
      it_behaves_like "a gallery that leaves the card's actions intact"

      it "shows the whole of a cover taller than the window, scrolling the dialog instead of cropping it" do
        visit library_path
        find_product_card(product).click_button(gallery_button)
        expect_selected_cover(1)

        sizes = page.evaluate_script(<<~JS)
          (() => {
            const dialog = document.querySelector('[role="dialog"]');
            const figure = dialog.querySelector("figure");
            const frame = figure.querySelector('[style*="aspect-ratio"]');
            return { frame: frame.getBoundingClientRect().height, shown: figure.clientHeight, dialogScrolls: dialog.scrollHeight > dialog.clientHeight };
          })()
        JS
        # The square cover spans the dialog's width, which is taller than the 900px window allows.
        expect(sizes["frame"]).to be > 700
        expect(sizes["shown"]).to be >= sizes["frame"].floor
        expect(sizes["dialogScrolls"]).to be(true)
      end
    end

    context "on a phone", :mobile_view do
      it_behaves_like "a gallery that leaves the card's actions intact"
    end
  end

  describe("Search, sort and filtering") do
    before do
      @creator = create(:user, name: "A user")

      @j = create(:purchase, link: create(:product, user: @creator, name: "Product J", created_at: 50.minutes.ago, content_updated_at: 5.minutes.ago), purchaser: @user)
      @i = create(:purchase, link: create(:product, user: @creator, name: "Product I", created_at: 40.minutes.ago, content_updated_at: 6.minutes.ago), purchaser: @user)
      @h = create(:purchase, link: create(:product, user: @creator, name: "Product H", created_at: 13.minutes.ago), purchaser: @user)
      @g = create(:purchase, link: create(:product, user: @creator, name: "Product G", created_at: 14.minutes.ago), purchaser: @user)
      @f = create(:purchase, link: create(:product, user: @creator, name: "Product F", created_at: 15.minutes.ago), purchaser: @user)
      @e = create(:purchase, link: create(:product, user: @creator, name: "Product E", created_at: 16.minutes.ago), purchaser: @user)
      @d = create(:purchase, link: create(:product, user: @creator, name: "Product D", created_at: 17.minutes.ago), purchaser: @user)
      @c = create(:purchase, link: create(:product, user: @creator, name: "Product C", created_at: 18.minutes.ago), purchaser: @user)
      @b = create(:purchase, link: create(:product, user: @creator, name: "Product B", created_at: 19.minutes.ago), purchaser: @user)
      @a = create(:purchase, link: create(:product, user: @creator, name: "Product A", created_at: 20.minutes.ago), purchaser: @user)

      Link.import(refresh: true, force: true)
    end

    it("allows the purchaser to sort the library") do
      visit "/library"

      # default sorting by recently
      expect(page).to have_field("Sort by", text: "Recently Updated")
      scroll_to find_product_card(@b.link)
      expect(page).to have_product_card(count: 10)
      expect_to_show_purchases_in_order([@j, @i, @h, @g, @f, @e, @d, @c, @b, @a])
      expect(page).to have_current_path(library_path)

      # Sort by purchase date
      select "Purchase Date", from: "Sort by"
      scroll_to find_product_card(@i.link)
      expect_to_show_purchases_in_order([@a, @b, @c, @d, @e, @f, @g, @h, @i, @j])
      expect(page).to have_current_path(library_path(sort: "purchase_date"))

      # Sort by recently updated
      select "Recently Updated", from: "Sort by"
      scroll_to find_product_card(@j.link)
      scroll_to find_product_card(@b.link)
      expect_to_show_purchases_in_order([@j, @i, @h, @g, @f, @e, @d, @c, @b, @a])
      expect(page).to have_current_path(library_path(sort: "recently_updated"))
    end

    it("allows the purchaser to search the library") do
      visit("/library")
      search_field = find_field("Search products")
      search_field.fill_in with: "product B"
      search_field.native.send_keys(:enter)
      expect(page).to have_product_card(count: 1)
      expect(page).to have_product_card(@b.link)
      search_field.set("product C")
      search_field.native.send_keys(:enter)
      expect(page).to have_product_card(count: 1)
      expect(page).to have_product_card(@c.link)
    end

    it("allows the purchaser to search the library by creator name") do
      searched_creator = create(:named_user, name: "Wombat Workshop")
      wombat_purchase = create(:purchase, link: create(:product, user: searched_creator, name: "Standalone Asset"), purchaser: @user)
      Link.import(refresh: true, force: true)

      visit("/library")
      search_field = find_field("Search products")
      search_field.fill_in with: "Wombat"
      search_field.native.send_keys(:enter)
      expect(page).to have_product_card(count: 1)
      expect(page).to have_product_card(wombat_purchase.link)
    end

    it "allows the purchaser to filter products by creator" do
      @another_creator = create(:user, username: nil, name: "Another user")
      create(:product, user: @another_creator, name: "Another Creator's Product C")
      create(:product, user: @another_creator, name: "Another Creator's Product D")
      another_a = create(:purchase, link: create(:product, user: @another_creator, name: "Another Creator's Product A", content_updated_at: 3.minutes.ago), purchaser: @user)
      another_b = create(:purchase, link: create(:product, user: @another_creator, name: "Another Creator's Product B", content_updated_at: 2.minutes.ago), purchaser: @user)
      # another_creator has 4 total products but just 2 purchased by this user to ensure counts reflect user purchases only
      Link.import(refresh: true, force: true)
      visit "/library"

      expect(page).to have_text("Showing 1-12 of 12")
      expect(find("label", text: @creator.name)).to have_text("(10)")
      expect(find("label", text: @another_creator.name)).to have_text("(2)")

      expect(find_field("All Creators", visible: false).checked?).to eq(true)
      find_and_click("label", text: @creator.name)
      # The filter now applies on the server, so wait for the refreshed page before
      # reading checkbox state, which Capybara does not retry.
      expect(page).to have_text("Showing 1-10 of 10")
      expect(find_field("All Creators", visible: false).checked?).to eq(false)
      expect(find_field(@creator.name, visible: false).checked?).to eq(true)
      expect(find_field(@another_creator.name, visible: false).checked?).to eq(false)
      scroll_to find_product_card(@b.link)
      expect(page).to have_product_card(count: 10)
      expect_to_show_purchases_in_order([@j, @i, @h, @g, @f, @e, @d, @c, @b, @a])

      find_and_click("label", text: @creator.name)
      expect(page).to have_text("Showing 1-12 of 12")
      find_and_click("label", text: @another_creator.name)
      expect(page).to have_text("Showing 1-2 of 2")
      expect(find_field(@creator.name, visible: false).checked?).to eq(false)
      expect(find_field(@another_creator.name, visible: false).checked?).to eq(true)
      expect(find_field("All Creators", visible: false).checked?).to eq(false)
      expect(page).to have_product_card(count: 2)
      expect_to_show_purchases_in_order([another_b, another_a])

      find_and_click("label", text: "All Creators")
      expect(page).to have_text("Showing 1-12 of 12")
      expect(find_field("All Creators", visible: false).checked?).to eq(true)
      expect(find_field(@creator.name, visible: false).checked?).to eq(false)
      expect(find_field(@another_creator.name, visible: false).checked?).to eq(false)
      scroll_to find_product_card(@d.link)
      expect_to_show_purchases_in_order([another_b, another_a, @j, @i, @h, @g, @f, @e, @d, @c, @b, @a])
    end

    it "limits the creator filter list to 5 with a show more" do
      creator_2 = create(:named_user, name: "User 2")
      create(:purchase, link: create(:product, user: creator_2), purchaser: @user)
      create(:purchase, link: create(:product, user: creator_2), purchaser: @user)
      create(:purchase, link: create(:product, user: creator_2), purchaser: @user)
      create(:purchase, link: create(:product, user: creator_2), purchaser: @user)
      create(:purchase, link: create(:product, user: creator_2), purchaser: @user)

      creator_3 = create(:named_user, name: "User 3")
      create(:purchase, link: create(:product, user: creator_3), purchaser: @user)
      create(:purchase, link: create(:product, user: creator_3), purchaser: @user)
      create(:purchase, link: create(:product, user: creator_3), purchaser: @user)
      create(:purchase, link: create(:product, user: creator_3), purchaser: @user)

      creator_4 = create(:named_user, name: "User 4")
      create(:purchase, link: create(:product, user: creator_4), purchaser: @user)
      create(:purchase, link: create(:product, user: creator_4), purchaser: @user)
      create(:purchase, link: create(:product, user: creator_4), purchaser: @user)

      creator_5 = create(:named_user, name: "User 5")
      create(:purchase, link: create(:product, user: creator_5), purchaser: @user)
      create(:purchase, link: create(:product, user: creator_5), purchaser: @user)

      creator_6 = create(:named_user, name: "User 6")
      create(:purchase, link: create(:product, user: creator_6), purchaser: @user)

      Link.import(refresh: true, force: true)
      visit "/library"

      expect(page).to have_selector("label", text: @creator.name)
      expect(page).to have_selector("label", text: creator_2.name)
      expect(page).to have_selector("label", text: creator_3.name)
      expect(page).to have_selector("label", text: creator_4.name)
      expect(page).to have_selector("label", text: creator_5.name)
      expect(page).to_not have_selector("label", text: creator_6.name)

      find(".creator").click_on("Show more")
      expect(page).to have_selector("label", text: creator_6.name)
      expect(find(".creator")).to_not have_text("Show more")
    end

    it "sorts the creator list alphabetically by name" do
      # Give the alphabetically-later creators MORE products than the earlier ones, so
      # this spec fails if the list ever goes back to sorting by product count.
      creator_named_zed = create(:named_user, name: "Zed")
      create(:purchase, link: create(:product, user: creator_named_zed), purchaser: @user)
      create(:purchase, link: create(:product, user: creator_named_zed), purchaser: @user)
      create(:purchase, link: create(:product, user: creator_named_zed), purchaser: @user)
      create(:purchase, link: create(:product, user: creator_named_zed), purchaser: @user)
      create(:purchase, link: create(:product, user: creator_named_zed), purchaser: @user)

      creator_named_mia = create(:named_user, name: "Mia")
      create(:purchase, link: create(:product, user: creator_named_mia), purchaser: @user)
      create(:purchase, link: create(:product, user: creator_named_mia), purchaser: @user)
      create(:purchase, link: create(:product, user: creator_named_mia), purchaser: @user)

      creator_named_bob = create(:named_user, name: "Bob")
      create(:purchase, link: create(:product, user: creator_named_bob), purchaser: @user)

      Link.import(refresh: true, force: true)
      visit "/library"

      # @creator is "A user" — alphabetical order is A user, Bob, Mia, Zed regardless of counts
      expect(page).to have_selector("label:has(input[type=checkbox]):nth-of-type(2)", text: @creator.name, visible: false)
      expect(page).to have_selector("label:has(input[type=checkbox]):nth-of-type(3)", text: creator_named_bob.name, visible: false)
      expect(page).to have_selector("label:has(input[type=checkbox]):nth-of-type(4)", text: creator_named_mia.name, visible: false)
      expect(page).to have_selector("label:has(input[type=checkbox]):nth-of-type(5)", text: creator_named_zed.name, visible: false)
    end

    it "updates creator counts when toggling archived filter" do
      another_creator = create(:named_user, name: "Another Creator")
      @a.update!(is_archived: true)
      @b.update!(is_archived: true)
      @c.update!(is_archived: true)

      create(:purchase, link: create(:product, user: another_creator, name: "Another Product 1"), purchaser: @user)
      create(:purchase, link: create(:product, user: another_creator, name: "Another Product 2"), purchaser: @user)
      create(:purchase, link: create(:product, user: another_creator, name: "Another Product 3"), purchaser: @user, is_archived: true)

      Link.import(refresh: true, force: true)
      visit "/library"

      expect(page).to have_text("Showing 1-9 of 9")
      expect(find("label", text: @creator.name)).to have_text("(7)")
      expect(find("label", text: another_creator.name)).to have_text("(2)")

      find_and_click("label", text: "Show archived only")

      expect(page).to have_text("Showing 1-4 of 4")
      expect(find("label", text: @creator.name)).to have_text("(3)")
      expect(find("label", text: another_creator.name)).to have_text("(1)")

      find_and_click("label", text: "Show archived only")

      expect(page).to have_text("Showing 1-9 of 9")
      expect(find("label", text: @creator.name)).to have_text("(7)")
      expect(find("label", text: another_creator.name)).to have_text("(2)")
    end
  end

  it "allow marking deleted by the buyer" do
    purchase = create(:purchase, purchaser: @user)
    Link.import(refresh: true, force: true)

    visit "/library"
    expect(page).to have_product_card(purchase.link)

    within find_product_card(purchase.link).hover do
      find_and_click "[aria-label='Open product action menu']"
    end
    click_on "Remove from library"
    expect(page).to have_text("Remove #{purchase.link_name} from your library?")
    # The buyer is told removal is reversible, because it is: the row survives and support can
    # clear the flag (gumroad-private#1762).
    expect(page).to have_text("our support team can put the card back")
    click_on "Confirm"

    wait_for_ajax
    expect(page).to_not have_product_card(purchase.link)
    expect(purchase.reload.is_deleted_by_buyer).to be(true)
  end

  it "paginates results and shows the next page when a page link is clicked" do
    products = []
    30.times do |n|
      product = create(:product, name: "Product #{n}", price_cents: 0)
      products << product
      create(:purchase, link: product, purchaser: @user)
    end

    Link.import(refresh: true, force: true)
    visit library_path

    expect(page).to have_text("Showing 1-15 of 30 products")
    15.times do |n|
      expect(page).to have_product_card(products[29 - n], exact_text: true)
    end
    15.times do |n|
      expect(page).to_not have_product_card(products[n], exact_text: true)
    end

    within find("[role='navigation'][aria-label='Pagination']") do
      click_on "2"
    end

    expect(page).to have_text("Showing 16-30 of 30 products")
    15.times do |n|
      expect(page).to have_product_card(products[n], exact_text: true)
    end
    15.times do |n|
      expect(page).to_not have_product_card(products[29 - n], exact_text: true)
    end

    within find("[role='navigation'][aria-label='Pagination']") do
      click_on "Previous"
    end
    expect(page).to have_text("Showing 1-15 of 30 products")
    expect(page).to have_product_card(products[29], exact_text: true)
  end

  it "does not render pagination when all results fit on one page" do
    10.times do |n|
      create(:purchase, link: create(:product, name: "Product #{n}", price_cents: 0), purchaser: @user)
    end

    Link.import(refresh: true, force: true)
    visit library_path

    expect(page).to have_text("Showing 1-10 of 10 products")
    expect(page).to_not have_selector("[role='navigation'][aria-label='Pagination']")
  end

  describe "server-side pagination" do
    before do
      @solo_creator = create(:user, name: "Solo creator")
      @solo = create(:purchase, link: create(:product, user: @solo_creator, name: "Solo Product", price_cents: 0), purchaser: @user)
      20.times { |n| create(:purchase, link: create(:product, name: "Bulk Product #{n}", price_cents: 0), purchaser: @user) }

      Link.import(refresh: true, force: true)
    end

    it "serves the last page when the requested page is past the end" do
      visit "/library?page=99"

      expect(page).to have_text("Showing 16-21 of 21 products")
      expect(page).to have_product_card(count: 6)
    end

    it "goes back to the first page of the narrowed set when a filter is applied from a deep page" do
      visit "/library?page=2"
      expect(page).to have_text("Showing 16-21 of 21 products")

      # 21 distinct creators, so the facet list is truncated to 5 until this is clicked.
      find_and_click("button", text: "Show more")
      find_and_click("label", text: @solo_creator.name)

      expect(page).to have_text("Showing 1-1 of 1 products")
      expect(page).to have_product_card(@solo.link)
      expect(page).to_not have_selector("[role='navigation'][aria-label='Pagination']")
    end

    it "restores a sorted, paged view from its URL alone" do
      visit "/library?sort=purchase_date&page=2"

      expect(page).to have_text("Showing 16-21 of 21 products")
      expect(page).to have_field("Sort by", text: "Purchase Date")
      # The bookmarked page must be the one highlighted, not just the one rendered.
      expect(page).to have_selector("[role='navigation'][aria-label='Pagination'] [aria-current='page']", text: "2")
    end
  end

  describe "bundle purchases" do
    let(:purchase) { create(:purchase, purchaser: @user, link: create(:product, :bundle)) }
    before do
      purchase.create_artifacts_and_send_receipt!
      14.times do |i|
        product = create(:product, name: "Product #{i}")
        create(:purchase, link: product, purchaser: @user)
      end
    end

    it "filters by bundle" do
      visit library_path
      (0..13).each do |i|
        expect(page).to have_section("Product #{i}", exact: true)
      end
      expect(page).to have_section("Bundle Product 2")
      expect(page).to_not have_section("Bundle Product 1")

      select_combo_box_option search: "Bundle", from: "Bundles"
      (0..13).each do |i|
        expect(page).to_not have_section("Product #{i}", exact: true)
      end

      within_section "Bundle Product 2", section_element: :article do
        expect(page).to have_link("Bundle Product 2", href: purchase.product_purchases.second.url_redirect.download_page_url)
      end
      within_section "Bundle Product 1", section_element: :article do
        expect(page).to have_link("Bundle Product 1", href: purchase.product_purchases.first.url_redirect.download_page_url)
      end
    end

    context "product was previously not a bundle" do
      before do
        purchase.update!(is_bundle_purchase: false)
      end

      it "shows the card for that product" do
        visit library_path

        search_field = find_field("Search products")
        search_field.fill_in with: "Bundle"
        search_field.native.send_keys(:enter)

        expect(page).to have_selector("[itemprop='name']", text: "Bundle", exact_text: true)
      end
    end
  end

  it "allows the application of multiple filters/sorts at once" do
    seller1 = create(:user, name: "Seller 1")
    seller2 = create(:user, name: "Seller 2")
    purchase1 = create(:purchase, purchaser: @user, link: create(:product, name: "Audiobook 1", user: seller1))
    purchase2 = create(:purchase, purchaser: @user, link: create(:product, name: "Course 1", user: seller1, content_updated_at: 1.day.ago))
    create(:purchase, purchaser: @user, link: create(:product, name: "Audiobook 2", user: seller2))
    create(:purchase, purchaser: @user, link: create(:product, name: "Course 2", user: seller2))

    visit library_path({ creators: seller1.external_id })

    expect(page).to have_checked_field("Seller 1")
    expect(page).to have_unchecked_field("Seller 2")
    expect(page).to have_unchecked_field("All Creators")

    expect_to_show_purchases_in_order([purchase1, purchase2])
    expect(page).to_not have_section("Course 2")
    expect(page).to_not have_section("Audiobook 2")

    select "Purchase Date", from: "Sort by"
    expect_to_show_purchases_in_order([purchase2, purchase1])
    expect(page).to_not have_section("Course 2")
    expect(page).to_not have_section("Audiobook 2")

    search_field = find_field("Search products")
    search_field.fill_in with: "Audiobook 1"
    search_field.native.send_keys(:enter)
    expect(page).to have_section("Audiobook 1")
    expect(page).to_not have_section("Course 1")
    expect(page).to_not have_section("Course 2")
    expect(page).to_not have_section("Audiobook 2")
  end

  it "shows navigation" do
    visit library_path

    expect(page).to have_tab_button("Purchases")
    expect(page).to have_tab_button("Saved")
    expect(page).to have_tab_button("Following")
    expect(page).to have_tab_button("Reviews")
  end

  context "reviews page" do
    let(:user) { create(:user) }

    context "user has reviews" do
      let(:seller) { create(:user, name: "Seller") }
      let!(:reviews) do
        build_list(:product_review, 3) do |review, i|
          review.purchase.purchaser = user
          review.message = if i > 0 then "Message #{i}" else nil end
          review.update!(rating: i + 1)
          review.link.update!(user: seller, name: "Product #{i}")
          review.purchase.update!(seller:)
        end
      end
      let!(:thumbnail) { create(:thumbnail, product: reviews.first.link) }

      it "shows the user's reviews" do
        login_as user
        visit library_path

        select_tab "Reviews"
        expect(page).to have_current_path(reviews_path)

        expect(page).to have_text("You've reviewed all your products!")
        expect(page).to have_link("Discover more", href: discover_url(host: DISCOVER_DOMAIN))

        within find("tr", text: "Product 0") do
          expect(page).to have_image(src: thumbnail.url)
          expect(page).to_not have_text('"')
          expect(page).to have_link("Product 0", href: reviews.first.link.long_url(recommended_by: "library"))
          expect(page).to have_link("Seller", href: reviews.first.link.user.profile_url)
          expect(page).to have_selector("[aria-label='1 star']")
          click_on "Edit"
        end

        within "form" do
          expect(page).to have_radio_button("1 star", checked: true)
          (2..5).each do |i|
            expect(page).to have_radio_button("#{i} stars", checked: false)
          end
          click_on "Edit"
          choose "4 stars"
          fill_in "Want to leave a written review?", with: "Message 0"
          click_on "Update review"
        end

        expect(page).to have_alert(text: "Review submitted successfully!")

        # Saving closes the edit popover, so the saved review is read off the row.
        expect(page).to have_no_button("Update review")

        within find("tr", text: "Product 0") do
          expect(page).to have_selector("[aria-label='4 stars']")
          expect(page).to have_text('"Message 0"')
        end

        within find("tr", text: "Product 0") do
          click_on "Edit", match: :first
          expect(page).to have_selector("[aria-label='4 stars']")
          expect(page).to have_text('"Message 0"')
        end

        reviews.first.reload
        expect(reviews.first.rating).to eq(4)
        expect(reviews.first.message).to eq("Message 0")

        within find("tr", text: "Product 1") do
          # Products without a thumbnail use an inline placeholder
          expect(page).to have_image(src: "data:image/")
          expect(page).to have_text("Message 1")
          expect(page).to have_link("Product 1", href: reviews.second.link.long_url(recommended_by: "library"))
          expect(page).to have_link("Seller", href: reviews.second.link.user.profile_url)
          expect(page).to have_selector("[aria-label='2 stars']")
        end

        within find("tr", text: "Product 2") do
          expect(page).to have_image(src: "data:image/")
          expect(page).to have_text("Message 2")
          expect(page).to have_link("Product 2", href: reviews.third.link.long_url(recommended_by: "library"))
          expect(page).to have_link("Seller", href: reviews.third.link.user.profile_url)
          expect(page).to have_selector("[aria-label='3 stars']")
        end
      end
    end

    context "user has purchases awaiting review" do
      let!(:product1) { create(:product, name: "Product 1") }
      let!(:product2) { create(:product, name: "Product 2") }
      let!(:product3) { create(:product, name: "Product 3") }
      let!(:purchase1) { create(:purchase, purchaser: user, link: product1) }
      let!(:purchase2) { create(:purchase, purchaser: user, link: product2) }
      let!(:purchase3) { create(:purchase, purchaser: user, link: product3, created_at: 3.years.ago) }
      let!(:thumbnail) { create(:thumbnail, product: product1) }

      before { purchase3.seller.update!(disable_reviews_after_year: true) }

      it "does not show the empty state placeholder when there are purchases awaiting review" do
        login_as user
        visit reviews_path

        expect(page).not_to have_text("You haven't bought anything... yet!")
        expect(page).not_to have_text("Once you do, it'll show up here so you can review them.")
        expect(page).not_to have_link("Discover products", href: discover_url(host: DISCOVER_DOMAIN))
      end

      it "saves the rating as soon as a star is tapped, before Post review is clicked" do
        login_as user
        visit reviews_path

        within "[role='listitem']", text: "Product 1" do
          choose "3 stars"
        end

        expect(page).to have_alert(text: "Rating saved! Add a written review to tell others more.")
        expect(purchase1.reload.product_review.rating).to eq(3)
      end

      it "shows review forms for purchases awaiting review" do
        login_as user
        visit library_path

        select_tab "Reviews"

        within "[role='listitem']", text: "Product 1" do
          expect(page).to have_image(src: thumbnail.url)
          expect(page).to have_link("Product 1", href: product1.long_url(recommended_by: "library"))
          expect(page).to have_link(product1.user.username, href: product1.user.profile_url)
          fill_in "Want to leave a written review?", with: "Message 1"
          choose "1 star"
          click_on "Post review"
        end
        expect(page).to have_alert(text: "Review submitted successfully!")
        expect(page).to_not have_selector("[role='listitem']", text: "Product 1")

        within "[role='listitem']", text: "Product 2" do
          expect(page).to have_field("Want to leave a written review?", focused: true)
          expect(page).to have_link("Product 2")
          choose "2 stars"
          click_on "Post review"
        end
        expect(page).to have_alert(text: "Review submitted successfully!")
        expect(page).to_not have_selector("[role='listitem']", text: "Product 2")

        expect(page).to_not have_selector("[role='listitem']", text: "Product 3")

        review1 = purchase1.reload.product_review
        expect(review1.rating).to eq(1)
        expect(review1.message).to eq("Message 1")

        review2 = purchase2.reload.product_review
        expect(review2.rating).to eq(2)
        expect(review2.message).to be_nil
      end
    end

    context "user has no purchases or reviews" do
      it "shows a placeholder" do
        login_as user
        visit reviews_path
        expect(page).to have_text("You haven't bought anything... yet!")
        expect(page).to have_text("Once you do, it'll show up here so you can review them.")
        expect(page).to have_link("Discover products", href: discover_url(host: DISCOVER_DOMAIN))
      end
    end
  end
end
