# frozen_string_literal: true

require "spec_helper"

describe "Manage page that a seller's own site opens for a signed-in buyer", type: :request do
  let(:seller) { create(:named_seller) }
  let(:membership) { create(:membership_purchase, link: create(:membership_product, user: seller), email: "buyer@example.com").subscription }
  let(:manage_path) { manage_subscription_path(membership.external_id) }
  let(:emailed_link_page) { new_subscription_magic_link_url(membership.external_id, host: DOMAIN) }

  before { Feature.activate_user(:membership_manage_sessions, seller) }

  # A new session for each request: the browser sends back none of the cookies it was given.
  def without_cookies(host: DOMAIN)
    session = open_session { _1.host! host }
    yield session
    session.response
  end

  def ask_for_session(subscription, scopes: "manage_memberships")
    access_token = create("doorkeeper/access_token", application: create(:oauth_application, owner: seller), resource_owner_id: seller.id, scopes:).token
    without_cookies(host: URI.parse(UrlService.api_domain_with_protocol).host) do
      _1.post "/v2/subscribers/#{subscription.external_id}/manage_session", params: { access_token: }
    end
  end

  def manage_session = Rack::Utils.parse_query(URI.parse(ask_for_session(membership).parsed_body.dig("manage_session", "url")).query)["manage_session"]

  def manage_page(**params) = without_cookies { _1.get manage_path, params: }

  def page_props(page) = JSON.parse(CGI.unescapeHTML(page.body[/data-page="([^"]+)"/, 1])).fetch("props")

  def update_membership(**params)
    without_cookies { _1.put subscription_path(membership.external_id), params: { use_existing_card: true, perceived_upgrade_price_cents: 0, **params }, as: :json }
  end

  it "gives the seller's server a link that opens the page for an hour, with no login and no emailed link" do
    freeze_time
    answer = ask_for_session(membership).parsed_body

    expect(answer["success"]).to be(true)
    expect(answer["manage_session"]["expires_at"]).to eq(1.hour.from_now.as_json)
    url = answer["manage_session"]["url"]
    expect(url).to start_with("#{UrlService.domain_with_protocol}#{manage_path}?manage_session=")

    page = without_cookies { _1.get url }
    expect(page).to have_http_status(:ok)
    expect(page_props(page)).to include("manage_session" => Rack::Utils.parse_query(URI.parse(url).query)["manage_session"])

    travel 1.hour + 1.second
    expect(without_cookies { _1.get url }.location).to eq(emailed_link_page)
  end

  it "leaves no cookie that would outlive the session, and gives its address to no analytics tag" do
    tags = ->(page) { page.body.scan(/gr:(\w+):enabled" content="(\w+)"/).to_h }
    trackers = %w[google_analytics fb_pixel tiktok_pixel]

    page = manage_page(manage_session:)
    expect(page.cookies).not_to include(membership.cookie_key)
    expect(tags.(page)).to eq(trackers.index_with("false"))

    page = manage_page(token: membership.refresh_token)
    expect(page.cookies).to include(membership.cookie_key)
    expect(tags.(page)).to eq(trackers.index_with("true"))
  end

  it "takes an update, a new card and a cancellation from the page, all without a cookie" do
    allow_any_instance_of(Subscription::UpdaterService).to receive(:perform).and_return({ success: true })
    expect(update_membership).to have_http_status(:not_found)
    expect(update_membership(manage_session:).parsed_body).to eq("success" => true)

    products = ->(**proof) { [{ price: 0, subscription_id: membership.external_id, permalink: membership.link.unique_permalink, **proof }] }
    set_up_card = ->(**proof) { without_cookies { _1.post stripe_setup_intents_path, params: { products: products.(**proof) }, as: :json } }
    allow(CardParamsHelper).to receive_messages(check_for_errors: nil, build_chargeable: nil)
    expect(set_up_card.()).to have_http_status(:not_found)
    expect(set_up_card.(manage_session:)).to have_http_status(:unprocessable_content)

    cancel = ->(**proof) { without_cookies { _1.post unsubscribe_by_user_subscription_path(membership.external_id), params: proof } }
    expect(cancel.().location).to eq(emailed_link_page)
    expect(membership.reload).not_to be_pending_cancellation
    session = manage_session
    expect(cancel.(manage_session: session).location).to eq(manage_subscription_url(membership.external_id, host: DOMAIN, manage_session: session))
    expect(membership.reload).to be_pending_cancellation
  end

  it "asks for the CAPTCHA also when the saved card pays or nothing is due" do
    allow(GlobalConfig).to receive(:get).and_call_original
    allow(GlobalConfig).to receive(:get).with("RECAPTCHA_MONEY_SITE_KEY").and_return("site-key")
    allow_any_instance_of(PurchasesController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)
    expect_any_instance_of(Subscription::UpdaterService).not_to receive(:perform)

    expect(update_membership(manage_session:).parsed_body).to include("success" => false, "error_message" => ValidateRecaptcha::CAPTCHA_FAILURE_MESSAGE)
  end

  it "opens only the seller's own live memberships, for a token that may manage memberships, while the flag is on" do
    %w[view_sales edit_sales account].each { |scopes| expect(ask_for_session(membership, scopes:)).to have_http_status(:forbidden) }

    other_membership = create(:membership_purchase).subscription
    expect(ask_for_session(other_membership).parsed_body).to eq("success" => false, "message" => "The subscriber was not found.")

    session = manage_session
    Feature.deactivate_user(:membership_manage_sessions, seller)
    expect(ask_for_session(membership)).to have_http_status(:not_found)
    expect(manage_page(manage_session: session).location).to eq(emailed_link_page)

    Feature.activate_user(:membership_manage_sessions, seller)
    membership.end_subscription!
    expect(ask_for_session(membership).parsed_body).to eq("success" => false, "message" => "This membership has ended.")
  end

  it "opens nothing for a seller whose account is suspended" do
    seller.update_column(:user_risk_state, "suspended_for_fraud")

    response = ask_for_session(membership)
    expect(response).to have_http_status(:forbidden)
    expect(response.parsed_body).to eq("success" => false, "message" => "Your account is not active.")
  end

  describe "a change that would make the member pay more" do
    let(:product) do
      prices = ->(monthly, yearly) { { "monthly" => { enabled: true, price_cents: monthly }, "yearly" => { enabled: true, price_cents: yearly } } }
      create(:membership_product_with_preset_tiered_pricing, user: seller, is_multiseat_license: true, recurrence_price_values: [prices.(3_00, 30_00), prices.(5_00, 50_00), prices.(8_00, 80_00)])
    end
    let(:lower_tier) { product.tiers.find_by!(name: "First Tier") }
    let(:current_tier) { product.tiers.find_by!(name: "Second Tier") }
    let(:higher_tier) { product.tiers.find_by!(name: "Tier 3") }
    let(:membership) do
      purchase = create(:membership_purchase, link: product, tier: current_tier, email: "buyer@example.com", price_cents: 10_00, quantity: 2, credit_card: create(:indian_stripe_credit_card, card_country: "US"))
      purchase.subscription.tap { _1.update!(credit_card: purchase.credit_card) }
    end

    before do
      allow_any_instance_of(Subscription).to receive(:charge!).and_raise("Nothing may be charged here.")
    end

    def plan(tier: current_tier, recurrence: "monthly", quantity: 2, **params)
      price = tier.prices.alive.find_by!(recurrence:).price_cents * quantity
      { price_id: product.prices.alive.find_by!(recurrence:).external_id, variants: [tier.external_id], quantity:, perceived_price_cents: price, perceived_upgrade_price_cents: 0, **params }
    end

    def due_today(tier: current_tier, recurrence: "monthly", quantity: 2)
      full = tier.prices.alive.find_by!(recurrence:).price_cents * quantity
      full - membership.prorated_discount_price_cents(calculate_as_of: Time.current.end_of_day)
    end

    def terms = Subscription.find(membership.id).then { [_1.next_payment_terms, _1.original_purchase.quantity, _1.original_purchase.id, _1.credit_card_id, _1.cancelled_at, _1.email] }

    def ask_the_member(**requested)
      have_enqueued_mail(CustomerLowPriorityMailer, :subscription_change_confirmation).with(membership.id, requested: a_hash_including(requested)).once
    end

    let(:any_question) { have_enqueued_mail(CustomerLowPriorityMailer, :subscription_change_confirmation) }

    it "asks the member by email and changes nothing" do
      session = manage_session
      {
        { quantity: 3 } => { price_cents: 15_00, recurrence: "monthly", quantity: 3, option_id: current_tier.external_id, restart: false },
        { tier: higher_tier } => { price_cents: 16_00, recurrence: "monthly", quantity: 2, option_id: higher_tier.external_id, restart: false },
        { recurrence: "yearly" } => { price_cents: 100_00, recurrence: "yearly", quantity: 2, option_id: current_tier.external_id, restart: false },
      }.each do |change, requested|
        before = terms
        response = nil
        expect { response = update_membership(manage_session: session, **plan(**change), perceived_upgrade_price_cents: due_today(**change)) }.to ask_the_member(**requested)
        expect(response.parsed_body).to eq(
          "success" => false,
          "requires_member_confirmation" => true,
          "error_message" => "We emailed a link to #{EmailRedactorService.redact(membership.email)}. Open it to confirm."
        )
        expect(terms).to eq(before)
      end
    end

    it "asks also when the browser is the member's own, because the seller's site opened the page" do
      allow_any_instance_of(PurchasesController).to receive(:manages_subscription?).and_return(true)
      expect { update_membership(manage_session:, **plan(quantity: 3), perceived_upgrade_price_cents: due_today(quantity: 3)) }.to ask_the_member(quantity: 3)
    end

    it "saves no card and no address with a change that waits for the member" do
      before = terms
      expect_any_instance_of(Subscription::UpdaterService).not_to receive(:get_chargeable)
      expect do
        update_membership(manage_session:, **plan(quantity: 3), perceived_upgrade_price_cents: due_today(quantity: 3), use_existing_card: false, contact_info: { email: "someone@example.com", full_name: "Someone Else" })
      end.to ask_the_member(quantity: 3)
      expect(terms).to eq(before)
      expect(membership.original_purchase.reload.full_name).not_to eq("Someone Else")
    end

    it "asks before a restart, also when the membership only has a cancellation ahead" do
      session = manage_session
      membership.update!(cancelled_at: 1.week.from_now, cancelled_by_buyer: true)
      expect { update_membership(manage_session: session, **plan) }.to ask_the_member(restart: true, price_cents: 10_00)
      expect(membership.reload).to be_pending_cancellation
    end

    it "asks before a change that costs less for one payment and more for one month" do
      yearly = plan(recurrence: "yearly")
      membership.original_purchase.update!(displayed_price_cents: 100_00, price_cents: 100_00)
      membership.last_payment_option.update!(price: product.prices.alive.find_by!(recurrence: "yearly"))
      expect(yearly[:perceived_price_cents]).to eq(membership.reload.next_payment_terms[:price_cents])
      expect { update_membership(manage_session:, **plan) }.to ask_the_member(price_cents: 10_00, recurrence: "monthly")
      expect(membership.reload.scheduled_plan_change).to be_nil
    end

    it "measures a new change against the one that is already scheduled" do
      scheduled = create(:subscription_plan_change, subscription: membership, tier: lower_tier, recurrence: "monthly", quantity: 1, perceived_price_cents: 3_00)
      session = manage_session
      expect { update_membership(manage_session: session, **plan(tier: lower_tier)) }.to ask_the_member(price_cents: 6_00, quantity: 2, keeps_plan: false)
      expect { update_membership(manage_session: session, **plan, keep_current_plan: true) }.to ask_the_member(price_cents: 10_00, quantity: 2, keeps_plan: true)
      expect(scheduled.reload).not_to be_deleted
    end

    describe "with a discount code" do
      # Before the discount, the member pays $5 for each of 2 seats.
      def give_discount(offer_code, price_cents:)
        purchase = membership.original_purchase
        purchase.update!(offer_code:, displayed_price_cents: price_cents)
        purchase.create_purchase_offer_code_discount!(
          offer_code:,
          offer_code_amount: offer_code.amount,
          offer_code_is_percent: offer_code.is_percent?,
          pre_discount_minimum_price_cents: 5_00,
          duration_in_billing_cycles: offer_code.duration_in_billing_cycles
        )
        membership.reload
      end

      def percent_off(amount_percentage, **code) = create(:percentage_offer_code, user: seller, products: [product], amount_percentage:, **code)

      it "asks before a change that is free until the discount ends, and dearer after it" do
        first_year_free = [{ "months" => 0, "amount_percentage" => 100 }, { "months" => 12, "amount_percentage" => 0 }]
        give_discount(create(:tiered_offer_code, user: seller, products: [product], amount_percentage: 100, ownership_duration_tiers: first_year_free), price_cents: 0)
        before = terms
        session = manage_session
        expect { update_membership(manage_session: session, **plan(tier: higher_tier, perceived_price_cents: 0)) }.to ask_the_member(price_cents: 0, regular_price_cents: 16_00)
        expect(terms).to eq(before)
        expect { expect(update_membership(manage_session: session, **plan(tier: lower_tier, perceived_price_cents: 0)).parsed_body).to include("success" => true) }.not_to any_question
        expect(membership.reload).to have_attributes(tier: lower_tier, current_subscription_price_cents: 0, regular_price_cents: 6_00)
      end

      it "asks before a change that costs less until the discount ends, and more after it" do
        give_discount(create(:offer_code, user: seller, products: [product], amount_cents: 2_00, duration_in_billing_cycles: 3), price_cents: 6_00)
        expect do
          update_membership(manage_session:, **plan(tier: lower_tier, quantity: 4, perceived_price_cents: 4_00))
        end.to ask_the_member(price_cents: 4_00, regular_price_cents: 12_00)
        expect(membership.reload.scheduled_plan_change).to be_nil
      end

      it "asks nobody about a dearer plan that a discount without an end keeps free" do
        give_discount(percent_off(100), price_cents: 0)
        expect { expect(update_membership(manage_session:, **plan(tier: higher_tier, perceived_price_cents: 0)).parsed_body).to include("success" => true) }.not_to any_question
        expect(membership.reload.tier).to eq(higher_tier)
      end

      it "measures a new change against the scheduled one with and without the discount" do
        give_discount(percent_off(50, duration_in_billing_cycles: 3), price_cents: 5_00)
        scheduled = create(:subscription_plan_change, subscription: membership, tier: lower_tier, recurrence: "monthly", quantity: 2, perceived_price_cents: 3_00)
        session = manage_session
        expect { update_membership(manage_session: session, **plan(perceived_price_cents: 5_00), keep_current_plan: true) }.to ask_the_member(price_cents: 5_00, regular_price_cents: 10_00, keeps_plan: true)
        expect(scheduled.reload).not_to be_deleted
        { 2 => 3_00, 1 => 1_50 }.each do |quantity, price_cents|
          expect { expect(update_membership(manage_session: session, **plan(tier: lower_tier, quantity:, perceived_price_cents: price_cents)).parsed_body).to include("success" => true) }.not_to any_question
          expect(membership.reload.scheduled_plan_change).to have_attributes(tier: lower_tier, quantity:, perceived_price_cents: price_cents)
        end
      end
    end

    it "asks nobody about a cheaper plan, the same plan or an unpaid renewal of the same plan" do
      session = manage_session
      expect { expect(update_membership(manage_session: session, **plan).parsed_body).to include("success" => true) }.not_to any_question
      expect { expect(update_membership(manage_session: session, **plan(tier: lower_tier)).parsed_body).to include("success" => true) }.not_to any_question
      expect(membership.reload.scheduled_plan_change).to have_attributes(tier: lower_tier, perceived_price_cents: 6_00)

      membership.scheduled_plan_change.mark_deleted!
      travel 40.days
      expect(membership.reload).to be_overdue_for_charge
      late_session = manage_session
      expect_any_instance_of(Subscription::UpdaterService).to receive(:charge_user!).and_raise(Subscription::UpdateFailed, "Card declined.")
      expect do
        expect(update_membership(manage_session: late_session, **plan, perceived_upgrade_price_cents: 10_00).parsed_body).to eq("success" => false, "error_message" => "Card declined.")
      end.not_to any_question
    end

    it "keeps the member's email address, which the question goes to" do
      update_membership(manage_session:, **plan, contact_info: { email: "someone@example.com", full_name: "New Name" })
      expect(membership.original_purchase.reload).to have_attributes(email: "buyer@example.com", full_name: "New Name")
    end

    it "sends only a few emails an hour about one membership" do
      session = manage_session
      ask = -> { update_membership(manage_session: session, **plan(quantity: 3), perceived_upgrade_price_cents: due_today(quantity: 3)).parsed_body }
      expect { PurchasesController::MAX_CONFIRMATION_EMAILS_PER_HOUR.times { ask.() } }.to any_question.exactly(PurchasesController::MAX_CONFIRMATION_EMAILS_PER_HOUR).times

      answer = nil
      expect { answer = ask.() }.not_to any_question
      expect(answer["success"]).to be(false)
      expect(answer["error_message"]).to start_with("We can't email another link yet.")
      expect(answer).not_to include("requires_member_confirmation")
    end

    it "still asks when the seller's link has expired and the member's own access lets the request in" do
      session = manage_session
      allow_any_instance_of(PurchasesController).to receive(:manages_subscription?).and_return(true)
      travel 2.hours
      expect_any_instance_of(Subscription::UpdaterService).not_to receive(:charge_user!)
      expect do
        expect(update_membership(manage_session: session, **plan(quantity: 3), perceived_upgrade_price_cents: due_today(quantity: 3)).parsed_body).to include("requires_member_confirmation" => true)
      end.to any_question
    end

    it "asks nothing more of a member who opened the page with the link in an email" do
      allow_any_instance_of(PurchasesController).to receive(:manages_subscription?).and_return(true)
      expect_any_instance_of(Subscription::UpdaterService).to receive(:charge_user!).and_raise(Subscription::UpdateFailed, "Card declined.")
      expect do
        expect(update_membership(**plan(quantity: 3), perceived_upgrade_price_cents: due_today(quantity: 3)).parsed_body).to include("error_message" => "Card declined.")
      end.not_to any_question
    end
  end

  describe "in a frame on the seller's own site" do
    before do
      Feature.activate_user(:embedded_checkout, seller)
      seller.update!(embedded_checkout_sites: ["https://example.com"])
    end

    def component(page) = JSON.parse(CGI.unescapeHTML(page.body[/data-page="([^"]+)"/, 1])).fetch("component")

    def frame_ancestors(page) = page.headers["Content-Security-Policy"][/frame-ancestors ([^;]+)/, 1]

    it "shows its own page, only on the sites that the seller lists and while both flags are on" do
      session = manage_session
      page = manage_page(manage_session: session, embed: true)
      expect(component(page)).to eq("Subscriptions/EmbeddedManage")
      expect(page_props(page)).to include("manage_session" => session, "scheduled_change" => nil)
      expect(frame_ancestors(page)).to eq("'self' https://example.com https://www.example.com")
      expect(page.headers.keys.map(&:downcase)).not_to include("x-frame-options")

      in_a_tab = manage_page(manage_session: session)
      Feature.deactivate_user(:embedded_checkout, seller)
      [in_a_tab, manage_page(manage_session: session, embed: true)].each do |other|
        expect(component(other)).to eq("Subscriptions/Manage")
        expect(frame_ancestors(other)).to be_nil
      end

      Feature.activate_user(:embedded_checkout, seller)
      Feature.deactivate_user(:membership_manage_sessions, seller)
      expect(manage_page(manage_session: session, embed: true).location).to eq(emailed_link_page)
    end

    it "says that the page has expired where a browser would refuse to show the page that emails a link" do
      session = manage_session
      travel 1.hour + 1.second

      [manage_page(manage_session: session, embed: true), manage_page(embed: true), manage_page(token: membership.refresh_token, embed: true)].each do |page|
        expect(component(page)).to eq("Subscriptions/EmbeddedManage")
        expect(page_props(page)).to include("expired" => true)
        expect(page_props(page)).not_to include("subscription")
        expect(frame_ancestors(page)).to include("https://example.com")
      end

      cancel = without_cookies { _1.post unsubscribe_by_user_subscription_path(membership.external_id), params: { manage_session: session, embed: true }, as: :json }
      expect(page_props(cancel)).to include("expired" => true)
      expect(membership.reload).not_to be_pending_cancellation
    end

    it "says that a membership has ended, which a new link cannot change" do
      session = manage_session
      membership.end_subscription!

      page = manage_page(manage_session: session, embed: true)
      expect(component(page)).to eq("Subscriptions/EmbeddedManage")
      expect(page_props(page)).to include("ended" => "ended", "is_installment_plan" => false)
      expect(page_props(page)).not_to include("subscription")
      expect(page_props(manage_page(embed: true))).to include("expired" => true)
    end

    it "stays in the frame after a cancellation, without the message of the page in a tab" do
      session = manage_session
      browser = open_session { _1.host! DOMAIN }
      browser.post unsubscribe_by_user_subscription_path(membership.external_id), params: { manage_session: session, embed: true }, as: :json
      expect(browser.response.location).to eq(manage_subscription_url(membership.external_id, host: DOMAIN, embed: true, manage_session: session))
      expect(browser.request.flash).to be_empty
      expect(membership.reload).to be_pending_cancellation

      browser.follow_redirect!
      expect(page_props(browser.response)["subscription"]).to include("pending_cancellation" => true)
    end

    context "when the seller offers a lower price to a buyer who cancels" do
      let(:membership) do
        card = create(:indian_stripe_credit_card, card_country: Compliance::Countries::USA.alpha2)
        product = create(:membership_product_with_preset_tiered_pricing, user: seller, recurrence_price_values: [{ "monthly": { enabled: true, price_cents: 10_00 } }, { "monthly": { enabled: true, price_cents: 20_00 } }])
        create(:percentage_cancellation_discount_offer_code, user: seller, products: [product], amount_percentage: 25)
        subscription = create(:subscription, link: product, credit_card: card)
        create(:membership_purchase, subscription:, link: product, tier: product.tiers.first, price_cents: 10_00, displayed_price_cents: 10_00, credit_card: card)
        subscription
      end

      before { Feature.activate_user(Subscription::CancellationOffer::FEATURE, seller) }

      # A frame on another site gets no cookies, so it never sees a message that the server leaves for the next page.
      it "confirms acceptance in the frame without a cookie" do
        session = manage_session
        revision = Subscription::CancellationOffer.new(membership).plan_revision
        accept = lambda do |terms|
          browser = open_session { _1.host! DOMAIN }
          browser.post accept_cancellation_offer_subscription_path(membership.external_id), params: { manage_session: session, embed: true, plan_revision: revision, **terms }, headers: { "X-Inertia" => "true" }, as: :json
          expect(browser.request.flash).to be_empty
          if browser.response.redirect?
            expect(browser.response.location).to eq(manage_subscription_url(membership.external_id, host: DOMAIN, embed: true, manage_session: session))
            browser.follow_redirect!
            page_props(browser.response)
          else
            browser.response.parsed_body.fetch("props")
          end
        end

        offer = { "price" => 7_50, "regular_price" => 10_00, "payments" => 3, "plan_revision" => revision }
        [{ price_cents: 5_00, payments: 3 }, { price_cents: 7_50, payments: nil }].each do |old_terms|
          expect(accept.(old_terms)).to include("offer_accepted" => false, "subscription" => hash_including("next_charge_price" => 10_00, "cancellation_offer" => offer))
        end
        expect(accept.({ price_cents: 7_50, payments: 3 })).to include("offer_accepted" => true, "subscription" => hash_including("next_charge_price" => 7_50, "cancellation_offer" => nil))
      end
    end

    it "shows the change that the buyer scheduled, not the seller's new price, here and in a tab, and lets the buyer take back a dearer one" do
      scheduled = create(:subscription_plan_change, subscription: membership, tier: membership.tier, recurrence: "yearly", quantity: 2, perceived_price_cents: 20_00)
      new_price = create(:subscription_plan_change, subscription: membership, tier: membership.tier, for_product_price_change: true, effective_on: 1.month.from_now)
      [manage_page(manage_session:, embed: true), manage_page(manage_session:)].each do |page|
        expect(page_props(page)["scheduled_change"]).to eq(
          "option_id" => membership.tier.external_id, "name" => membership.tier.name, "recurrence" => "yearly", "quantity" => 2, "price" => 20_00
        )
      end

      scheduled.update!(perceived_price_cents: 1_00 * 12 * 2)
      current_plan = { price_id: membership.price.external_id, variants: [membership.tier.external_id], quantity: 1 }
      expect(update_membership(manage_session:, **current_plan, keep_current_plan: true).parsed_body).to include("success" => true)
      expect(scheduled.reload).to be_deleted
      expect(new_price.reload).not_to be_deleted
    end
  end

  it "refuses a session of another membership, a malformed one, and one from before a transfer to another account" do
    other_membership = create(:membership_purchase, link: membership.link).subscription
    [other_membership.manage_session(expires_at: 1.hour.from_now), "nonsense", ["a"], { a: "b" }].each do |session|
      expect(manage_page(manage_session: session).location).to eq(emailed_link_page)
    end

    session = manage_session
    membership.update!(is_transferred: true, user: create(:user))
    expect(manage_page(manage_session: session).location).to eq(emailed_link_page)
  end
end
