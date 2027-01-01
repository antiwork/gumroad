# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"

describe("Main Settings Scenario", type: :system, js: true) do
  let(:user) { create(:user, name: "Gum") }

  before do
    login_as user
  end

  describe "sub navigation" do
    it "displays main, payments, password, and advanced sections" do
      visit settings_main_path

      expect(page).to have_tab_button "Settings"
      expect(page).to have_tab_button "Payments"
      expect(page).to have_tab_button "Password and authentication"
      expect(page).to have_tab_button "Advanced"
    end
  end

  context "when email is present" do
    it "allows user to update settings" do
      visit settings_main_path
      new_email = "k@gumroad.com"
      within_section "User details", section_element: :section do
        fill_in("Email", with: new_email)
      end
      click_on("Update settings")

      expect(page).to have_alert(text: "Your account has been updated!")
      expect(user.reload.unconfirmed_email).to eq new_email
    end

    it "normalizes input and saves the username" do
      visit settings_main_path
      raw_username = "Katsuya 123 !@#"
      normalized_username = "katsuya123"
      within_section "User details", section_element: :section do
        expect(page).to have_link(user.subdomain, href: user.subdomain_with_protocol)
        fill_in("Username", with: raw_username)
        new_subdomain = Subdomain.from_username(normalized_username)
        expect(page).to have_link(new_subdomain, href: "#{PROTOCOL}://#{new_subdomain}")
      end
      click_on("Update settings")
      expect(page).to have_alert(text: "Your account has been updated!")
      expect(user.reload.username).to eq normalized_username
    end
  end

  context "when email is empty" do
    it "shows a validation error on save" do
      visit settings_main_path

      within_section "User details", section_element: :section do
        fill_in("Email", with: "")
      end

      click_on("Update settings")

      within_section "User details", section_element: :section do
        validation_message = find_field("Email").native.attribute("validationMessage")
        expect(validation_message).to eq "Please fill out this field."
      end
    end
  end

  describe "Unconfirmed email" do
    context "when email is verified" do
      it "doesn't show resend link" do
        visit settings_main_path

        within_section "User details", section_element: :section do
          expect(find_field("Email").value).to eq user.email
        end
        expect(page).to_not have_link("Resend confirmation?")
      end
    end

    context "when email is not verified" do
      before do
        user.update!(email: "n00b@gumroad.com")
      end

      it "allows resending email confirmation" do
        visit settings_main_path

        within_section "User details", section_element: :section do
          expect(find_field("Email").value).to eq "n00b@gumroad.com"
        end
        expect(page).to have_text("This email address has not been confirmed yet. Resend confirmation?")
        click_on "Resend confirmation?"

        expect(page).to have_alert(text: "Confirmation email resent!")
        expect(page).to_not have_link("Resend confirmation?")
      end

      # "Resend confirmation?" is the only button inside this <form>. While it was a bare <button>
      # with no type it defaulted to submit, which made it the form's default button: Enter in the
      # email field resent the confirmation instead of doing nothing. LinkButton pins type="button".
      it "does not resend the confirmation email when the seller presses Enter in the email field" do
        visit settings_main_path

        expect(page).to have_button("Resend confirmation?")
        within_section "User details", section_element: :section do
          find_field("Email").send_keys(:enter)
        end

        expect(page).to have_button("Resend confirmation?")
        expect(page).to_not have_alert(text: "Confirmation email resent!")
      end
    end
  end

  context "when logged user has role admin" do
    let(:seller) { create(:named_seller) }

    include_context "with switching account to user as admin for seller"

    it "disables the form" do
      visit settings_main_path
      expect(page).not_to have_link("Password and authentication")
      expect(page).not_to have_button("Update settings")
      expect(page).not_to have_selector(".js-invalidate-active-sessions-trigger", text: "Sign out from all active sessions")
    end
  end

  describe "purchasing power parity" do
    it "allows the user to update the settings" do
      visit settings_main_path

      expect(page).to have_unchecked_field("Enable purchasing power parity")
      check "Enable purchasing power parity"
      fill_in "Maximum PPP discount", with: "50"
      check "Apply only if the customer is currently located in the country of their payment method"
      click_on "Update settings"
      expect(page).to have_alert(text: "Your account has been updated!")
      user.reload
      expect(user.purchasing_power_parity_enabled).to eq(true)
      expect(user.purchasing_power_parity_limit).to eq(50)
      expect(user.purchasing_power_parity_payment_verification_disabled).to eq(false)


      visit settings_main_path
      expect(page).to have_checked_field("Enable purchasing power parity")
      fill_in "Maximum PPP discount", with: ""
      uncheck "Apply only if the customer is currently located in the country of their payment method"
      uncheck "Enable purchasing power parity"
      expect(page).to_not have_field("Maximum PPP discount")
      expect(page).to_not have_field("Apply only if the customer is currently located in the country of their payment method")
      click_on "Update settings"
      expect(page).to have_alert(text: "Your account has been updated!")
      user.reload
      expect(user.purchasing_power_parity_enabled).to eq(false)
      expect(user.purchasing_power_parity_limit).to eq(nil)
      expect(user.purchasing_power_parity_payment_verification_disabled).to eq(true)

      visit settings_main_path
      expect(page).to have_unchecked_field("Enable purchasing power parity")
    end

    describe "excluding products" do
      before do
        @product_1 = create(:product, user:, name: "Product 1")
        @product_2 = create(:product, user:, name: "Product 2")

        user.update(purchasing_power_parity_enabled: true)
      end

      it "allows the user to exclude certain products" do
        visit settings_main_path

        select_combo_box_option "Product 2", from: "Products to exclude"

        within_fieldset "Products to exclude" do
          expect(page).to have_button("Product 2")
        end

        click_on "Update settings"

        expect(page).to have_alert(text: "Your account has been updated!")
        user.reload

        expect(user.purchasing_power_parity_excluded_product_external_ids).to eq([@product_2.external_id])
        expect(@product_1.reload.purchasing_power_parity_enabled?).to eq(true)
        expect(@product_2.reload.purchasing_power_parity_enabled?).to eq(false)
      end

      it "allows the user to exclude all products" do
        visit settings_main_path

        check "All products", unchecked: true

        within_fieldset "Products to exclude" do
          expect(page).to have_button("Product 1")
          expect(page).to have_button("Product 2")
        end

        click_on "Update settings"
        expect(page).to have_alert(text: "Your account has been updated!")
        user.reload

        expect(user.purchasing_power_parity_excluded_product_external_ids).to eq([@product_1.external_id, @product_2.external_id])
        expect(@product_1.reload.purchasing_power_parity_enabled?).to eq(false)
        expect(@product_2.reload.purchasing_power_parity_enabled?).to eq(false)
      end

      it "allows the user to remove all excluded products" do
        @product_1.update(purchasing_power_parity_disabled: true)
        @product_2.update(purchasing_power_parity_disabled: true)

        visit settings_main_path

        uncheck "All products", checked: true

        within_fieldset "Products to exclude" do
          expect(page).to_not have_button("Product 1")
          expect(page).to_not have_button("Product 2")
        end

        click_on "Update settings"
        expect(page).to have_alert(text: "Your account has been updated!")
        user.reload

        expect(user.purchasing_power_parity_excluded_product_external_ids).to eq([])
        expect(@product_1.reload.purchasing_power_parity_enabled?).to eq(true)
        expect(@product_2.reload.purchasing_power_parity_enabled?).to eq(true)
      end
    end
  end

  it "allows the user to disable review notifications" do
    visit settings_main_path
    uncheck "Reviews", checked: true
    click_on "Update settings"
    expect(page).to have_alert(text: "Your account has been updated!")
    expect(user.reload.disable_reviews_email).to eq(true)

    visit settings_main_path
    check "Reviews", unchecked: true
    click_on "Update settings"
    expect(page).to have_alert(text: "Your account has been updated!")
    expect(user.reload.disable_reviews_email).to eq(false)
  end

  describe "feature announcements" do
    it "starts off, and saves the choice without touching personalized product announcements" do
      state = -> { FeatureAnnouncementSubscription.state_for(user) }
      visit settings_main_path
      expect(page).to have_unchecked_field("Gumroad feature announcements")

      check "Gumroad feature announcements"
      click_on "Update settings"
      wait_until_true(sleep_interval: 0.1) { state.call == { subscribed: true, version: 1 } }
      expect(page).to have_alert(text: "Your account has been updated!")
      expect(user.reload.announcement_notification_enabled).to be(true)

      refresh
      uncheck "Gumroad feature announcements", checked: true
      click_on "Update settings"
      wait_until_true(sleep_interval: 0.1) { state.call == { subscribed: false, version: 2 } }

      # Saving again without a reload uses the version the redirect brought back.
      check "Gumroad feature announcements", unchecked: true
      click_on "Update settings"
      wait_until_true(sleep_interval: 0.1) { state.call == { subscribed: true, version: 3 } }
      expect(page).to have_checked_field("Gumroad feature announcements")
    end

    it "does not undo an unsubscribe made after the page loaded" do
      FeatureAnnouncementSubscription.update_from_settings!(user, subscribed: true, rendered_version: 0)
      visit settings_main_path
      expect(page).to have_checked_field("Gumroad feature announcements")

      FeatureAnnouncementSubscription.unsubscribe!(user, source: "unsubscribe_link")
      uncheck "Reviews", checked: true
      click_on "Update settings"

      expect(page).to have_alert(text: "Your account has been updated, but Feature announcements changed elsewhere, so that setting was not saved.")
      expect(page).to have_unchecked_field("Gumroad feature announcements")
      expect(FeatureAnnouncementSubscription.state_for(user)).to eq(subscribed: false, version: 2)
      expect(user.reload.disable_reviews_email).to be(true)

      check "Reviews", unchecked: true
      click_on "Update settings"
      wait_until_true(sleep_interval: 0.1) { !user.reload.disable_reviews_email }
      expect(FeatureAnnouncementSubscription.state_for(user)).to eq(subscribed: false, version: 2)
    end
  end

  describe "notifications table" do
    def notification_row(name) = find("th", exact_text: name).find(:xpath, "..")

    it "keeps the email-only rows' empty cell under the Mobile column on a wide screen" do
      visit settings_main_path

      mobile_column_x = find("th", exact_text: "Mobile").rect.x
      ["Personalized product announcements", "Gumroad feature announcements", "Comments", "Reviews"].each do |name|
        expect(notification_row(name).all("td").last.rect.x).to eq(mobile_column_x)
      end
    end

    it "shows a Mobile section only on the cards that have a mobile toggle", :mobile_view do
      visit settings_main_path

      within(notification_row("Purchases")) do
        expect(page).to have_text("Mobile")
        expect(page).to have_field(type: "checkbox", count: 2)
      end
      ["Personalized product announcements", "Gumroad feature announcements", "Comments", "Reviews"].each do |name|
        within(notification_row(name)) do
          expect(page).to have_text("Email")
          expect(page).to have_no_text("Mobile")
          expect(page).to have_field(type: "checkbox", count: 1)
        end
      end
    end
  end

  it "allows the user to toggle showing NSFW products" do
    visit settings_main_path

    expect(user.show_nsfw_products).to eq(false)
    expect(page).to have_unchecked_field("Show adult content in recommendations and search results")

    check "Show adult content in recommendations and search results"
    click_on "Update settings"

    expect(page).to have_alert(text: "Your account has been updated!")
    expect(user.reload.show_nsfw_products).to eq(true)

    visit settings_main_path
    expect(page).to have_checked_field("Show adult content in recommendations and search results")

    uncheck "Show adult content in recommendations and search results"
    click_on "Update settings"

    expect(page).to have_alert(text: "Your account has been updated!")
    expect(user.reload.show_nsfw_products).to eq(false)
  end

  describe "Refund policy" do
    context "when the refund policy is enabled" do
      before do
        user.update!(refund_policy_enabled: true)
        user.refund_policy.update!(max_refund_period_in_days: 0)
      end

      it "allows the user to update the refund policy" do
        visit settings_main_path
        expect(page).to have_field("Add a fine print to your refund policy", disabled: true)

        select "30-day money back guarantee", from: "Refund period"
        check "Add a fine print to your refund policy"
        fill_in "Fine print", with: "This is a sample fine print"

        click_on "Update settings"

        expect(page).to have_alert(text: "Your account has been updated!")

        refund_policy = user.refund_policy.reload
        expect(refund_policy.max_refund_period_in_days).to eq(30)
        expect(refund_policy.fine_print).to eq("This is a sample fine print")
      end
    end

    context "when the refund policy is disabled" do
      it "does not allow the user to update the refund policy" do
        visit settings_main_path
        expect(page).to_not have_field("Refund policy")
      end
    end
  end

  describe "Refund requests" do
    let(:switch_label) { 'Show a "Request a refund" link on receipts' }

    it "allows the user to turn off the link on receipts" do
      visit settings_main_path
      expect(page).to have_checked_field(switch_label)

      uncheck switch_label
      click_on "Update settings"
      expect(page).to have_alert(text: "Your account has been updated!")
      expect(user.reload.disable_buyer_refund_requests?).to be(true)

      visit settings_main_path
      expect(page).to have_unchecked_field(switch_label)
    end

    it "keeps the link on while a refund policy is enforced" do
      user.update!(disable_buyer_refund_requests: true, refund_policy_enforced: true)

      visit settings_main_path
      expect(page).to have_checked_field(switch_label, disabled: true)
      expect(page).to have_text("You can't turn this link off while Gumroad enforces a refund policy on your account because of a high rate of chargebacks.")
    end
  end

  describe "Download pages" do
    let(:switch_label) { "Show links to the Gumroad app on download pages" }

    it "allows the user to hide links to the Gumroad app" do
      visit settings_main_path
      expect(page).to have_checked_field(switch_label)

      uncheck switch_label
      click_on "Update settings"
      expect(page).to have_alert(text: "Your account has been updated!")
      expect(user.reload.hide_gumroad_app_links?).to be(true)

      visit settings_main_path
      expect(page).to have_unchecked_field(switch_label)
    end
  end

  context "Support email fallback" do
    # An unset support_email used to render the account email as the input's
    # placeholder, so "empty, falling back" looked identical to "explicitly set".
    it "names the account email in the description and leaves the field visibly empty" do
      visit settings_main_path

      within_section "Support", section_element: :section do
        field = find_field("Email")
        expect(field.value).to eq("")
        expect(field["placeholder"]).to eq("you@example.com")
        expect(page).to have_text("Leave blank to use your account email (#{user.email}).")
      end
    end

    it "keeps the fallback hint visible once a support email is set" do
      user.update!(support_email: "support@example.com")

      visit settings_main_path

      within_section "Support", section_element: :section do
        expect(find_field("Email").value).to eq("support@example.com")
        expect(page).to have_text("Leave blank to use your account email (#{user.email}).")
      end
    end
  end

  context "Product level support email" do
    let!(:product_1) { create(:product, user:, name: "Product 1", support_email: email_1) }
    let!(:product_2) { create(:product, user:, name: "Product 2", support_email: nil) }

    let(:email_1) { "support1@example.com" }
    let(:email_2) { "support2@example.com" }
    let(:email_3) { "support3@example.com" }

    it "allows adding new support emails" do
      visit settings_main_path

      click_on "Add a product specific email"

      within find_product_level_support_email_row(name: "No email set") do
        fill_in "Email", with: email_2
        select_combo_box_option "Product 2", from: "Products"
      end

      click_on "Update settings"

      expect(page).to have_alert(text: "Your account has been updated!")
      expect(product_1.reload.support_email).to eq email_1
      expect(product_2.reload.support_email).to eq email_2
    end

    it "allows deleting support email" do
      visit settings_main_path

      within find_product_level_support_email_row(name: email_1) do
        click_on "Delete email"
      end

      click_on "Update settings"

      expect(page).to have_alert(text: "Your account has been updated!")
      expect(product_1.reload.support_email).to be_nil
      expect(product_2.reload.support_email).to be_nil
    end

    it "does not allow same product to be selected for multiple emails" do
      visit settings_main_path

      click_on "Add a product specific email"

      within find_product_level_support_email_row(name: "No email set") do
        find(:label, text: "Products").click
        # Product 1 is not available because it already has an email.
        expect(page).to have_combo_box "Products", options: ["Product 2"]
      end
    end
  end

  def find_product_level_support_email_row(name:)
    find("[role=listitem] h4", text: name).ancestor("[role=listitem]")
  end
end
