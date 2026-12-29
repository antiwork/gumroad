# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"

describe("Payments Settings Scenario", type: :system, js: true) do
  def change_masked_tax_field(label)
    if has_field?(label, disabled: true, wait: 0)
      field = find_field(label, disabled: true)
      container = field.find(:xpath, "./ancestor::div[.//button[text()='Change']][1]")
      container.find("button", text: "Change", match: :first).click
    end
  end

  describe "PayPal section" do
    let(:user) { create(:user, name: "Gum") }

    before do
      login_as user
    end

    it "keeps the PayPal Connect email live until the seller edits the payout address" do
      user.update!(payment_address: "")
      create(:user_compliance_info, user:, birthday: Date.new(1990, 1, 1))
      create(:merchant_account_paypal, user:, charge_processor_merchant_id: "B66YJBBNCRW6L")
      allow_any_instance_of(MerchantAccount).to receive(:paypal_account_details).and_return({ "primary_email" => "connected@example.com" })

      visit settings_payments_path
      expect(page).to have_field("PayPal Email", with: "connected@example.com")

      fill_in "Minimum payout threshold", with: "150", fill_options: { clear: :backspace }
      click_on "Update settings"
      expect(page).to have_alert(text: "Thanks! You're all set.")
      expect(user.reload.payout_threshold_cents).to eq(15_000)
      expect(user.payment_address).to be_blank

      refresh
      fill_in "PayPal Email", with: "payouts@example.com"
      click_on "Update settings"
      expect(page).to have_alert(text: "Thanks! You're all set.")
      expect(user.reload.payment_address).to eq("payouts@example.com")
    end

    it "shows and enforces the minimum in the seller's payout currency once local minimums are on" do
      Redis::Namespace.new(:currencies, redis: $redis).set("INR", "92.82")
      user.update!(payment_address: "seller@example.com", payout_threshold_cents: 100_00)
      create(:user_compliance_info, user:, country: "India", state: "Karnataka", zip_code: "560001")
      Feature.activate_user(:local_payout_minimums, user)

      visit settings_payments_path
      expect(page).to have_field("Minimum payout threshold", with: "10")
      expect(page).to have_text("once the minimum balance of $10 (based on ₹1,000) is reached.")
      expect(page).to have_text("The minimum payout threshold for India is $10 (based on ₹1,000).")

      fill_in "Minimum payout threshold", with: "5", fill_options: { clear: :backspace }
      expect(page).to have_button("Update settings", disabled: true)

      fill_in "Minimum payout threshold", with: "25", fill_options: { clear: :backspace }
      click_on "Update settings"
      expect(page).to have_alert(text: "Thanks! You're all set.")
      expect(User.find(user.id).minimum_payout_amount_cents).to eq(25_00)
    end

    it "keeps a chosen threshold when the seller saves another setting while local minimums are off" do
      Redis::Namespace.new(:currencies, redis: $redis).set("INR", "92.82")
      user.update!(payment_address: "seller@example.com", payout_threshold_cents: 12_00, payout_threshold_chosen_by_seller: true)
      create(:user_compliance_info, user:, country: "India", state: "Karnataka", zip_code: "560001")

      visit settings_payments_path
      expect(page).to have_field("Minimum payout threshold", with: "12")
      select "Monthly", from: "Schedule"
      click_on "Update settings"
      expect(page).to have_alert(text: "Thanks! You're all set.")
      expect(user.reload.payout_frequency).to eq("monthly")
      expect(user.minimum_payout_amount_cents).to eq(100_00)

      Feature.activate_user(:local_payout_minimums, user)
      expect(User.find(user.id).minimum_payout_amount_cents).to eq(12_00)
    end

    it "renders Payments tab navigation" do
      visit settings_payments_path

      expect(page).to have_tab_button("Payments", open: true)
    end

    it "does not render the PayPal Connect section and points to checkout settings instead" do
      create(:user_compliance_info, user:)

      visit settings_payments_path

      expect(page).not_to have_link("Connect with PayPal")
      expect(page).to have_text("Looking for PayPal Connect?")
      expect(page).to have_link("Checkout settings", href: checkout_form_path)
    end
  end

  describe "VAT section" do
    let(:user) { create(:user, name: "Gum") }

    before do
      login_as user
    end

    context "when user cannot disable vat" do
      before do
        allow_any_instance_of(User).to receive(:can_disable_vat?).and_return(false)
      end

      it "doesn't render section" do
        visit settings_payments_path
        expect(page).not_to have_text("VAT")
      end
    end
  end

  describe "sticky header" do
    let(:user) { create(:named_user, payment_address: nil) }

    before do
      create(:user_compliance_info, user:)
      login_as user
    end

    def scroll_to_bottom
      find_field("Address") # the form has rendered, so the page is at its full height
      page.execute_script("const main = document.querySelector('main'); main.scrollTo(0, main.scrollHeight)")
    end

    it "keeps Update settings on screen after scrolling to the bottom of the page" do
      visit settings_payments_path
      scroll_to_bottom

      expect(page).to have_button("Update settings", obscured: false)
    end

    it "stops a field reached with Shift+Tab below the header rather than underneath it" do
      visit settings_payments_path
      # Park Address just above the scrolled area, with City (the next field) focused.
      page.execute_script(<<~JS, find_field("Address"), find_field("City"))
        const [address, city] = arguments;
        const main = address.closest("main");
        main.scrollTop += address.getBoundingClientRect().bottom - main.getBoundingClientRect().top + 1;
        city.focus({ preventScroll: true });
      JS
      page.driver.browser.action.key_down(:shift).send_keys(:tab).key_up(:shift).perform

      expect(page).to have_field("Address", focused: true, obscured: false)
    end

    it "shows a server-side save error when saving from the bottom of the page" do
      create(:ach_account, user:)
      user.update_columns(unconfirmed_email: user.email, email: nil)

      visit settings_payments_path
      scroll_to_bottom
      click_on "Update settings"

      expect(page).to have_status(text: "You have to confirm your email address before you can do that.", obscured: false)
    end
  end

  describe("Payout Information Collection", type: :system, js: true) do
    include_context "with Stripe API stubs"

    before do
      @user = create(:named_user, payment_address: nil)
      user_compliance_info = @user.fetch_or_build_user_compliance_info
      user_compliance_info.country = "United States"
      user_compliance_info.save!
      login_as @user
    end

    it "allows the (US based) creator to enter their kyc and ach information and it'll save it properly" do
      visit settings_payments_path

      fill_in("First name", with: "barnabas")
      fill_in("Last name", with: "barnabastein")
      fill_in("Address", with: "address_full_match")
      fill_in("City", with: "barnabasville")
      select("California", from: "State")
      fill_in("ZIP code", with: "12345")
      fill_in("Phone number", with: "(502) 254-1982")

      fill_in("Pay to the order of", with: "barnabas ngagy")
      fill_in("Routing number", with: "110000000")
      fill_in("Account number", with: "000123456789")
      fill_in("Confirm account number", with: "000123456789")

      expect(page).to have_content("Must exactly match the name on your bank account")
      expect(page).to have_content("Payouts will be made in USD.")

      select("1", from: "Day")
      select("January", from: "Month")
      select("1980", from: "Year")
      fill_in("Last 4 digits of SSN", with: "1235")

      click_on("Update settings")
      expect(page).to have_alert(text: "Thanks! You're all set.")
      expect(page).to have_content("Routing number")

      compliance_info = @user.alive_user_compliance_info
      expect(compliance_info.first_name).to eq("barnabas")
      expect(compliance_info.last_name).to eq("barnabastein")
      expect(compliance_info.street_address).to eq("address_full_match")
      expect(compliance_info.city).to eq("barnabasville")
      expect(compliance_info.state).to eq("CA")
      expect(compliance_info.zip_code).to eq("12345")
      expect(compliance_info.phone).to eq("+15022541982")
      expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
      expect(compliance_info.individual_tax_id).to eq("1235")
      expect(@user.active_ach_account.routing_number).to eq("110000000")
      expect(@user.active_ach_account.account_number_visual).to eq("******6789")
      expect(@user.stripe_account).to be_present
    end

    it "names the missing required fields when the save is blocked client-side" do
      visit settings_payments_path

      fill_in("First name", with: "barnabas")
      fill_in("Last name", with: "barnabastein")
      fill_in("Address", with: "address_full_match")
      select("California", from: "State")
      fill_in("Phone number", with: "(502) 254-1982")

      fill_in("Pay to the order of", with: "barnabas ngagy")
      fill_in("Routing number", with: "110000000")
      fill_in("Account number", with: "000123456789")
      fill_in("Confirm account number", with: "000123456789")
      fill_in("Last 4 digits of SSN", with: "1235")

      # City, ZIP code and the date of birth are left blank on purpose.
      expect do
        click_on("Update settings")
        expect(page).to have_status(text: "Please complete the required fields below:")
        expect(page).to have_status(text: "City")
        # The banner names the label a US seller actually sees, not the generic "Postal code".
        expect(page).to have_status(text: "ZIP code")
        expect(page).to have_status(text: "Date of birth")
      end.to_not change { @user.alive_user_compliance_info.reload.first_name }

      # Filling one of the named fields must not yank the seller away from it: the scroll-to-field
      # effect fires once per save attempt, not on every keystroke.
      fill_in("City", with: "barnabasville")
      expect(page).to have_field("City", with: "barnabasville", focused: true)

      fill_in("ZIP code", with: "12345")
      select("1", from: "Day")
      select("January", from: "Month")
      select("1980", from: "Year")

      click_on("Update settings")
      expect(page).to have_alert(text: "Thanks! You're all set.")
      expect(@user.alive_user_compliance_info.reload.first_name).to eq("barnabas")
    end

    it "keeps the specific validation message when one applies instead of the generic field list" do
      visit settings_payments_path

      fill_in("First name", with: "barnabas")
      fill_in("Last name", with: "barnabastein")
      fill_in("Address", with: "P.O. Box 123, Smith street")
      fill_in("City", with: "barnabasville")
      select("California", from: "State")
      fill_in("ZIP code", with: "12345")
      fill_in("Phone number", with: "(502) 254-1982")
      select("1", from: "Day")
      select("January", from: "Month")
      select("1980", from: "Year")
      fill_in("Last 4 digits of SSN", with: "1235")

      fill_in("Pay to the order of", with: "barnabas ngagy")
      fill_in("Routing number", with: "110000000")
      fill_in("Account number", with: "000123456789")
      fill_in("Confirm account number", with: "000123456789")

      click_on("Update settings")

      expect(page).to have_status(text: "We cannot accept a P.O. Box as a valid address.")
      expect(page).not_to have_status(text: "Please complete the required fields below:")
    end

    it "allows the creator to switch to debit card as payout method" do
      visit settings_payments_path

      choose "Debit Card"

      fill_in("First name", with: "barnabas")
      fill_in("Last name", with: "barnabastein")
      fill_in("Address", with: "123 barnabas st")
      fill_in("City", with: "barnabasville")
      select "California", from: "State"
      fill_in("ZIP code", with: "10110")

      select("1", from: "Day")
      select("January", from: "Month")
      select("1901", from: "Year")
      fill_in("Last 4 digits of SSN", with: "0000")
      fill_in("Phone number", with: "5022-541-982")

      fill_in_credit_card(number: "5200828282828210")

      click_on "Update settings"

      expect(page).to have_alert(text: "Thanks! You're all set.")
      compliance_info = @user.reload.alive_user_compliance_info
      expect(compliance_info.first_name).to eq("barnabas")
      expect(compliance_info.last_name).to eq("barnabastein")
      expect(compliance_info.street_address).to eq("123 barnabas st")
      expect(compliance_info.city).to eq("barnabasville")
      expect(compliance_info.state).to eq("CA")
      expect(compliance_info.zip_code).to eq("10110")
      expect(compliance_info.birthday).to eq(Date.new(1901, 1, 1))
      expect(compliance_info.individual_tax_id).to eq("0000")
      bank_account = @user.bank_accounts.alive.last
      expect(bank_account.type).to eq("CardBankAccount")
      expect(bank_account.account_number_last_four).to eq("8210")
    end

    it "allows the creator to update other info when they have a debit card connected" do
      creator = create(:user, payment_address: nil)
      create(:user_compliance_info, user: creator, phone: "+15022541982")
      create(:card_bank_account, user: creator)
      expect(creator.payout_frequency).to eq(User::PayoutSchedule::WEEKLY)

      login_as creator
      visit settings_payments_path
      expect(page).to have_select("Schedule", selected: "Weekly")
      select "Monthly", from: "Schedule"

      click_on "Update settings"

      expect(page).to have_alert(text: "Thanks! You're all set.")
      expect(creator.reload.payout_frequency).to eq(User::PayoutSchedule::MONTHLY)
      refresh
      expect(page).to have_select("Schedule", selected: "Monthly")
    end

    it "allows the creator to connect their Stripe account if they are from Brazil" do
      visit settings_payments_path
      expect(page).not_to have_field("Stripe")

      create(:user_compliance_info, user: @user, country: "Brazil")
      Feature.activate_user(:merchant_migration, @user)
      refresh
      choose "Stripe"
      expect(page).to have_text("You pay a 0% Gumroad fee on all sales.")
      expect(page).not_to have_selector("dt", text: "Direct sales")
      expect(page).to have_content("This feature is available in all countries where Stripe operates, except India, Indonesia, Malaysia, Mexico, Philippines, and Thailand.")
      expect(page).to have_link("all countries where Stripe operates", href: "https://stripe.com/en-in/global")
      OmniAuth.config.test_mode = true
      OmniAuth.config.mock_auth[:stripe_connect] = OmniAuth::AuthHash.new JSON.parse(File.open("#{Rails.root}/spec/support/fixtures/stripe_connect_omniauth.json").read)
      click_on "Connect with Stripe"

      expect(page).to have_alert(text: "You have successfully connected your Stripe account!")
      expect(page).to have_button("Disconnect")
      expect(page).not_to have_text("This feature is available in all countries where Stripe operates")
    end

    it "lists the sales fees for the selected payout method" do
      visit settings_payments_path

      choose "Debit Card"
      expect(page).to have_text("Your fees depend on how buyers find your product:")
      expect(page).to have_selector("dt", text: "Direct sales")
      expect(page).to have_selector("dd", text: "10% + 50¢ Gumroad fee + 2.9% + 30¢ processing fee")
      expect(page).to have_selector("dt", text: "Discover sales")
      expect(page).to have_selector("dd", text: "30%, processing fee included")
    end

    it "does not show the deprecated Stripe Connect option even if the can_connect_stripe flag is enabled" do
      visit settings_payments_path
      expect(page).not_to have_field("Stripe")

      @user.update!(can_connect_stripe: true)
      refresh
      expect(page).not_to have_field("Stripe")
    end

    it "allows the creator to disconnect their Stripe account" do
      create(:merchant_account_stripe_connect, user: @user)
      @user.check_merchant_account_is_linked = true
      @user.save!

      expect(@user.has_stripe_account_connected?).to be true

      visit settings_payments_path

      expect(page).to have_field("Stripe account", with: @user.stripe_connect_account.charge_processor_merchant_id, disabled: true)
      within_fieldset("Stripe account") { expect(page).to have_css(".text-success") }
      expect(page).not_to have_text("Card sales don't go to this Stripe account")
      click_on "Disconnect Stripe account"

      expect(page).to have_content("Pay to the order of")

      expect(@user.reload.has_stripe_account_connected?).to be false
      expect(@user.stripe_connect_account).to be nil
    end

    it "does not allow the creator to disconnect their Stripe account if it is in use" do
      create(:merchant_account_stripe_connect, user: @user)
      @user.check_merchant_account_is_linked = true
      @user.save!

      expect(@user.has_stripe_account_connected?).to be true

      allow_any_instance_of(User).to receive(:stripe_disconnect_allowed?).and_return false

      visit settings_payments_path

      expect(page).to have_content("You cannot disconnect your Stripe account because it is being used for active subscription or preorder payments.")

      expect(find_button("Disconnect Stripe account", disabled: true)[:disabled]).to eq "true"
    end

    it "shows a linked Stripe account that is not receiving card sales and keeps it manageable" do
      create(:user_compliance_info_business, user: @user, country: "Chile")
      Feature.activate_user(:merchant_migration, @user)
      merchant_account = create(:merchant_account_stripe_connect, user: @user)
      expect(@user.has_stripe_account_connected?).to be false

      visit settings_payments_path

      expect(page).to have_field("Stripe account", with: merchant_account.charge_processor_merchant_id, disabled: true)
      within_fieldset("Stripe account") { expect(page).not_to have_css(".text-success") }
      note = find("[role=status]", exact_text: "Card sales don't go to this Stripe account right now. They go to your Gumroad balance, and we pay them out on your regular payout schedule. Once a payout is scheduled, the Payouts page shows where it goes.")
      expect(note.evaluate_script("getComputedStyle(this).color")).to eq(find("legend", text: "Stripe account").evaluate_script("getComputedStyle(this).color"))
      expect(note).to have_link("Payouts page", href: balance_path)
      expect(page).to have_button("Disconnect Stripe account")
      expect(page).not_to have_button("Connect with Stripe")
    end

    it "allows Stripe Connect users to update payout schedule without compliance validation" do
      # Create a fresh user with Stripe Connect but no phone number to simulate the reported bug
      # where Stripe Connect users manage compliance info through Stripe, not Gumroad
      creator = create(:user, payment_address: nil)
      create(:user_compliance_info, user: creator, phone: nil)
      create(:merchant_account_stripe_connect, user: creator)
      creator.check_merchant_account_is_linked = true
      creator.save!

      expect(creator.has_stripe_account_connected?).to be true
      expect(creator.alive_user_compliance_info.phone).to be_blank
      expect(creator.payout_frequency).to eq(User::PayoutSchedule::WEEKLY)

      login_as creator
      visit settings_payments_path

      # Verify Stripe Connect section is shown (not the compliance form with phone field)
      expect(page).to have_button("Disconnect Stripe account")
      expect(page).not_to have_field("Phone number")

      # Change payout schedule and submit - the fix should skip compliance validation for Stripe Connect
      expect(page).to have_select("Schedule", selected: "Weekly")
      select "Monthly", from: "Schedule"

      click_on "Update settings"
      wait_for_ajax

      expect(page).to have_alert(text: "Thanks! You're all set.")
      expect(creator.reload.payout_frequency).to eq(User::PayoutSchedule::MONTHLY)
    end

    it "lets an Australian Stripe Connect user save the details Gumroad reports" do
      creator = create(:user, payment_address: nil)
      create(:user_compliance_info_empty, user: creator, country: "Australia")
      create(:merchant_account_stripe_connect, user: creator, country: "AU")
      creator.check_merchant_account_is_linked = true
      creator.save!

      login_as creator
      visit settings_payments_path

      expect(page).to have_button("Disconnect Stripe account")
      fill_in "First name", with: "Example"
      fill_in "Last name", with: "Seller"
      fill_in "Address", with: "1 Example Street"
      fill_in "City", with: "Sydney"
      select "New South Wales", from: "State"
      fill_in "Postal code", with: "2000"
      fill_in "Phone number", with: "0412 345 678"
      select "1", from: "Day"
      select "January", from: "Month"
      select "1980", from: "Year"

      click_on "Update settings"
      wait_for_ajax

      expect(page).to have_alert(text: "Thanks! You're all set.")
      expect(creator.reload.alive_user_compliance_info).to have_attributes(
        first_name: "Example",
        last_name: "Seller",
        street_address: "1 Example Street",
        city: "Sydney",
        state: "NSW",
        zip_code: "2000",
        country: "Australia",
        phone: "+61412345678",
        birthday: Date.new(1980, 1, 1),
      )
      expect(creator.stripe_connect_account).to be_present
      expect(creator.active_bank_account).to be_nil
    end

    it "does not allow saving placeholder state values" do
      visit settings_payments_path

      fill_in("First name", with: "barnabas")
      fill_in("Last name", with: "barnabastein")
      fill_in("Address", with: "address_full_match")
      fill_in("City", with: "barnabasville")
      select("State", from: "State")
      fill_in("ZIP code", with: "12345")
      fill_in("Phone number", with: "(502) 254-1982")

      fill_in("Pay to the order of", with: "barnabas ngagy")
      fill_in("Routing number", with: "110000000")
      fill_in("Account number", with: "000123456789")
      fill_in("Confirm account number", with: "000123456789")

      select("1", from: "Day")
      select("January", from: "Month")
      select("1980", from: "Year")
      fill_in("Last 4 digits of SSN", with: "1235")

      expect do
        click_on("Update settings")
        expect(page).to have_status(text: "Please select a valid state or province.")
      end.to_not change { @user.alive_user_compliance_info.reload.state }

      select("California", from: "State")
      expect do
        click_on("Update settings")
        wait_for_ajax
        expect(page).to have_alert(text: "Thanks! You're all set.")
      end.to change { @user.alive_user_compliance_info.reload.state }.to("CA")
    end

    it "does not allow saving placeholder state values for business" do
      visit settings_payments_path

      choose("Business")
      fill_in("Legal business name", with: "Acme")
      select("LLC (single member)", from: "Type")
      find_field("Address", match: :first).set("123 North street")
      find_field("City", match: :first).set("Barnesville")
      find_field("State", match: :first).select("State")
      find_field("ZIP code", match: :first).set("12345")
      fill_in("Business phone number", with: "15052229876")
      fill_in("Business Tax ID (EIN, or SSN for sole proprietors)", with: "123456789")

      fill_in("First name", with: "barnabas")
      fill_in("Last name", with: "barnabastein")
      all('input[id$="creator-street-address"]').last.set("address_full_match")
      all('input[id$="creator-city"]').last.set("barnabasville")
      all('select[id$="creator-state"]').last.select("California")
      all('input[id$="creator-zip-code"]').last.set("12345")
      fill_in("Phone number", with: "(502) 254-1982")

      fill_in("Pay to the order of", with: "barnabas ngagy")
      fill_in("Routing number", with: "110000000")
      fill_in("Account number", with: "000123456789")
      fill_in("Confirm account number", with: "000123456789")

      select("1", from: "Day")
      select("January", from: "Month")
      select("1980", from: "Year")
      fill_in("Last 4 digits of SSN", with: "1235")

      expect do
        click_on("Update settings")
        expect(page).to have_status(text: "Please select a valid state or province.")
      end.to_not change { @user.alive_user_compliance_info.reload.business_state }

      find_field("State", match: :first).select("California")
      expect do
        click_on("Update settings")
        wait_for_ajax
        expect(page).to have_alert(text: "Thanks! You're all set.")
      end.to change { @user.alive_user_compliance_info.reload.business_state }.to("CA")
    end

    describe "US-based creator with information set" do
      before do
        create(:ach_account_stripe_succeed, user: @user)
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.first_name = "barnabas"
        new_user_compliance_info.last_name = "barnabastein"
        new_user_compliance_info.street_address = "address_full_match"
        new_user_compliance_info.city = "barnabasville"
        new_user_compliance_info.state = "CA"
        new_user_compliance_info.zip_code = "12345"
        new_user_compliance_info.phone = "+15022541982"
        new_user_compliance_info.birthday = Date.new(1980, 1, 1)
        new_user_compliance_info.individual_tax_id = "1234"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows the creator to edit their personal info without changing their ach account" do
        visit settings_payments_path

        old_ach_account = @user.active_ach_account

        fill_in("Address", with: "address_full_match", fill_options: { clear: :backspace })
        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.state).to eq("CA")
        expect(compliance_info.zip_code).to eq("12345")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(compliance_info.individual_tax_id).to eq("1234")
        expect(@user.active_ach_account).to eq(old_ach_account)
      end

      it "shows masked SSN with eye icon toggle when tax ID has been entered" do
        visit settings_payments_path

        # Should show masked field, not an empty input
        ssn_field = find_field("Last 4 digits of SSN", disabled: true)
        expect(ssn_field.value).to eq("•••-••-••••")
        expect(ssn_field).to be_disabled

        # Toggle eye icon to reveal last 4 digits
        find("button[aria-label='Show last 4 digits']").click
        ssn_field = find_field("Last 4 digits of SSN", disabled: true)
        expect(ssn_field.value).to eq("•••-••-1234")

        # Toggle back to hide
        find("button[aria-label='Hide tax ID']").click
        ssn_field = find_field("Last 4 digits of SSN", disabled: true)
        expect(ssn_field.value).to eq("•••-••-••••")

        # Click Change to re-enable editing
        click_on("Change")
        ssn_field = find_field("Last 4 digits of SSN")
        expect(ssn_field).not_to be_disabled
        expect(ssn_field.value).to eq("")
      end

      it "allows the creator to edit their personal info that is locked at Stripe after account verification, and displays an error" do
        error_message = "You cannot change legal_entity[first_name] via API if an account is verified. Please contact us via https://support.stripe.com/contact if you need to change the information associated with this account."
        param = "legal_entity[first_name]"
        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info).and_raise(Stripe::InvalidRequestError.new(error_message, param))
        old_ach_account = @user.active_ach_account
        @user.merchant_accounts << create(:merchant_account, charge_processor_verified_at: Time.current)

        visit settings_payments_path
        expect(page).to have_alert(visible: false)

        fill_in("First name", with: "barny")
        click_on("Update settings")

        within(:alert, text: "You cannot change legal_entity[first_name] via API if an account is verified.")

        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.state).to eq("CA")
        expect(compliance_info.zip_code).to eq("12345")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(compliance_info.individual_tax_id).to eq("1234")
        expect(@user.active_ach_account).to eq(old_ach_account)
      end

      it "allows the creator to see and edit their ach account" do
        @user.mark_compliant!(author_id: @user.id)
        visit settings_payments_path

        expect(page).to have_field("Routing number", with: "110000000", disabled: true)
        expect(page).to have_field("Account number", with: "******6789", disabled: true)

        click_on("Change account")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("Routing number", with: "110000000")
        fill_in("Account number", with: "000111111116")
        fill_in("Confirm account number", with: "000111111116")
        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.state).to eq("CA")
        expect(compliance_info.zip_code).to eq("12345")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(compliance_info.individual_tax_id).to eq("1234")
        expect(@user.active_ach_account.routing_number).to eq("110000000")
        expect(@user.active_ach_account.account_number_visual).to eq("******1116")
      end

      it "does not show PayPal as a payout method as bank payouts are supported" do
        stub_const("GUMROAD_ADMIN_ID", create(:admin_user).id)

        visit settings_payments_path

        expect(page).not_to have_field("PayPal")
      end

      it "allows the creator to update the name on their account" do
        @user.mark_compliant!(author_id: @user.id)
        visit settings_payments_path

        fill_in "Pay to the order of", with: "Gumhead Moneybags", fill_options: { clear: :backspace }
        click_on("Update settings")
        expect(page).to have_alert(text: "Thanks! You're all set.")

        expect(@user.active_bank_account.account_holder_full_name).to eq("Gumhead Moneybags")
      end

      it "shows the verification section when identity verification is needed" do
        user = create(:user, username: nil, payment_address: nil)
        create(:user_compliance_info, user:, birthday: Date.new(1901, 1, 2))
        create(:ach_account_stripe_succeed, user:)
        create(:tos_agreement, user:)

        StripeMerchantAccountManager.create_account(user)

        create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::STRIPE_IDENTITY_DOCUMENT_ID)
        expect(user.user_compliance_info_requests.requested.
            where(field_needed: UserComplianceInfoFields::Individual::STRIPE_IDENTITY_DOCUMENT_ID).count).to eq(1)

        login_as user
        visit settings_payments_path
        expect(page).to have_section("Account status")
        expect(page).not_to have_status(text: "Your identity has been verified!")
      end

      it "hides the account status section when verification is not needed" do
        user = create(:user, username: nil, payment_address: nil)
        create(:user_compliance_info, user:, birthday: Date.new(1901, 1, 2))
        create(:ach_account_stripe_succeed, user:)
        create(:tos_agreement, user:)

        StripeMerchantAccountManager.create_account(user)

        expect(user.user_compliance_info_requests.requested.count).to eq(0)

        login_as user
        visit settings_payments_path

        expect(page).not_to have_section("Account status")

        expect(page).not_to have_status(text: "Your identity has been verified!")
      end

      it "does not show the verification section if Stripe account is not active" do
        user = create(:user, username: nil, payment_address: nil)
        create(:user_compliance_info, user:, birthday: Date.new(1901, 1, 2))
        create(:ach_account_stripe_succeed, user:)
        create(:tos_agreement, user:)

        merchant_account = StripeMerchantAccountManager.create_account(user)

        create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::TAX_ID)
        expect(user.user_compliance_info_requests.requested.
          where(field_needed: UserComplianceInfoFields::Individual::TAX_ID).count).to eq(1)

        login_as user
        visit settings_payments_path
        expect(page).to have_section("Account status")
        expect(page).not_to have_status(text: "Your identity has been verified!")

        merchant_account.mark_deleted!
        visit settings_payments_path
        expect(page).not_to have_status(text: "Your identity has been verified!")
      end

      context "when the creator has a business account" do
        let(:user) { create(:user, username: nil, payment_address: nil) }

        before do
          create(:user_compliance_info_business, user:, birthday: Date.new(1901, 1, 2))
          create(:ach_account_stripe_succeed, user:)
          create(:tos_agreement, user:)
        end

        let!(:merchant_account) { StripeMerchantAccountManager.create_account(user) }

        before do
          expect(user.merchant_accounts.alive.count).to eq(1)

          create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Business::STRIPE_COMPANY_DOCUMENT_ID)
          expect(user.user_compliance_info_requests.requested.
              where(field_needed: UserComplianceInfoFields::Business::STRIPE_COMPANY_DOCUMENT_ID).count).to eq(1)

          login_as user
        end

        it "renders the account selector" do
          visit settings_payments_path

          within_section("Payout method", section_element: :section) do
            expect(page).to have_text("Account type")
            expect(page).to have_radio_button("Business", checked: true)
          end
        end

        it "allows the creator to switch to individual account" do
          expect(user.alive_user_compliance_info.is_business).to be(true)

          visit settings_payments_path

          within_section("Payout method", section_element: :section) do
            expect(page).to have_text("Account type")
            expect(page).to have_radio_button("Business", checked: true)

            choose "Individual"
            fill_in("Phone number", with: "(502) 254-1982")
          end

          expect do
            expect do
              click_on "Update settings"
              wait_for_ajax
              expect(page).to have_alert(text: "Thanks! You're all set.")
            end.to change { user.reload.user_compliance_infos.count }.by(1)
          end.to change { user.alive_user_compliance_info.is_business }.to be(false)
        end
      end

      it "does not allow saving a P.O. Box address" do
        visit settings_payments_path

        choose "Individual"
        find_field("Address", match: :first).set("P.O. Box 123, Smith street")
        expect do
          click_on "Update settings"
          expect(page).to have_status(text: "We require a valid physical US address. We cannot accept a P.O. Box as a valid address.")
        end.to_not change { @user.alive_user_compliance_info.reload.street_address }
        find_field("Address", match: :first).set("123, Smith street")
        expect do
          click_on "Update settings"
          wait_for_ajax
          expect(page).to have_alert(text: "Thanks! You're all set.")
        end.to change { @user.alive_user_compliance_info.reload.street_address }.to("123, Smith street")

        choose "Business"
        fill_in "Legal business name", with: "Acme"
        select "LLC (single member)", from: "Type"
        find_field("Address", match: :first).set("PO Box 123 North street")
        find_field("City", match: :first).set("Barnesville")
        find_field("State", match: :first).select("California")
        find_field("ZIP code", match: :first).set("12345")
        fill_in "Business phone number", with: "15052229876"
        fill_in "Business Tax ID (EIN, or SSN for sole proprietors)", with: "123456789"
        expect do
          click_on "Update settings"
          expect(page).to have_status(text: "We require a valid physical US address. We cannot accept a P.O. Box as a valid address.")
        end.to_not change { @user.alive_user_compliance_info.reload.business_street_address }
        find_field("Address", match: :first).set("123 North street")
        expect do
          click_on "Update settings"
          wait_for_ajax
          expect(page).to have_alert(text: "Thanks! You're all set.")
          sleep 0.5 # Since the previous Alerts takes time to disappear, checking alert returns early before the api call is complete
        end.to change { @user.alive_user_compliance_info.reload.business_street_address }.to("123 North street")
        find(:css, "input[id$='creator-street-address']").set("po box 123 smith street")
        expect do
          click_on "Update settings"
          expect(page).to have_status(text: "We require a valid physical US address. We cannot accept a P.O. Box as a valid address.")
        end.to_not change { @user.alive_user_compliance_info.reload.street_address }
        find(:css, "input[id$='creator-street-address']").set("123 North street, Post Office Box 95")
        expect(UpdateUserComplianceInfo).not_to receive(:new)
        expect do
          click_on "Update settings"
          expect(page).to have_status(text: "We require a valid physical US address. We cannot accept a P.O. Box as a valid address.")
        end.to_not change { @user.alive_user_compliance_info.reload.street_address }
        expect(find(:css, "input[id$='creator-street-address']")["aria-invalid"]).to eq "true"
      end
    end

    describe "US business with non-US representative" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "United States"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
        expect(@user.active_bank_account).to be nil
        expect(@user.stripe_account).to be nil
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        choose "Business"

        fill_in("Legal business name", with: "US LLC with Brazilian rep")
        select("LLC (single member)", from: "Type")
        find_field("Address", match: :first).set("address_full_match")
        find_field("City", match: :first).set("NY")
        find_field("State", match: :first).select("New York")
        find_field("ZIP code", match: :first).set("10110")
        fill_in("Business phone number", with: "5052426789")
        fill_in("Business Tax ID (EIN, or SSN for sole proprietors)", with: "000000000")

        fill_in("First name", with: "Brazilian")
        fill_in("Last name", with: "Creator")
        all('select[id$="creator-country"]').last.select("Brazil")
        all('input[id$="creator-street-address"]').last.set("address_full_match")
        all('input[id$="creator-city"]').last.set("RDJ")
        all('select[id$="creator-state"]').last.select("Rio de Janeiro")
        find_field("Postal code").set("1001001")
        fill_in("Phone number", with: "987654321")
        fill_in("Cadastro de Pessoas Físicas (CPF)", with: "000.000.000-00")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "US LLC Brazilian Rep")
        fill_in("Routing number", with: "110000000")
        fill_in("Account number", with: "000123456789")
        fill_in("Confirm account number", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in USD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Routing number")

        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.is_business).to be true
        expect(compliance_info.business_name).to eq("US LLC with Brazilian rep")
        expect(compliance_info.business_street_address).to eq("address_full_match")
        expect(compliance_info.business_city).to eq("NY")
        expect(compliance_info.business_state).to eq("NY")
        expect(compliance_info.business_country).to eq("United States")
        expect(compliance_info.business_zip_code).to eq("10110")
        expect(compliance_info.business_phone).to eq("+15052426789")
        expect(compliance_info.business_type).to eq("single_member_llc")
        expect(compliance_info.business_tax_id).to eq("000000000")
        expect(compliance_info.first_name).to eq("Brazilian")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("RDJ")
        expect(compliance_info.state).to eq("RJ")
        expect(compliance_info.country).to eq("Brazil")
        expect(compliance_info.zip_code).to eq("1001001")
        expect(compliance_info.phone).to eq("+55987654321")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.routing_number).to eq("110000000")
        expect(@user.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.stripe_account.charge_processor_merchant_id).to be_present
      end

      it "saves without a tax ID from a representative who has no US one" do
        visit settings_payments_path

        choose "Business"

        fill_in("Legal business name", with: "US LLC with Algerian rep")
        select("LLC (single member)", from: "Type")
        find_field("Address", match: :first).set("address_full_match")
        find_field("City", match: :first).set("NY")
        find_field("State", match: :first).select("New York")
        find_field("ZIP code", match: :first).set("10110")
        fill_in("Business phone number", with: "5052426789")
        fill_in("Business Tax ID (EIN, or SSN for sole proprietors)", with: "000000000")

        fill_in("First name", with: "Algerian")
        fill_in("Last name", with: "Creator")
        all('select[id$="creator-country"]').last.select("Algeria")
        all('input[id$="creator-street-address"]').last.set("address_full_match")
        all('input[id$="creator-city"]').last.set("Algiers")
        find_field("Postal code").set("16000")
        fill_in("Phone number", with: "551234567")
        expect(find_field("Personal tax ID").value).to eq("")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "US LLC Algerian Rep")
        fill_in("Routing number", with: "110000000")
        fill_in("Account number", with: "000123456789")
        fill_in("Confirm account number", with: "000123456789")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")

        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.business_country).to eq("United States")
        expect(compliance_info.country).to eq("Algeria")
        expect(compliance_info.individual_tax_id).to be_blank
        expect(@user.reload.stripe_account.charge_processor_merchant_id).to be_present
      end
    end

    describe "US business with EIN already saved, editing non-EIN fields" do
      before do
        create(:ach_account_stripe_succeed, user: @user)
        ActiveRecord::Base.transaction do
          @user.alive_user_compliance_info.mark_deleted!
          create(
            :user_compliance_info_business,
            user: @user,
            business_type: UserComplianceInfo::BusinessTypes::SINGLE_MEMBER_LLC,
            business_phone: "+15052426789",
            phone: "+15022541982",
            birthday: Date.new(1980, 1, 1),
          )
        end
      end

      it "saves changes without rejecting the saved EIN" do
        visit settings_payments_path

        fill_in "Address", match: :first, with: "456 Updated Business Lane", fill_options: { clear: :backspace }

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")

        compliance_info = @user.reload.alive_user_compliance_info
        expect(compliance_info.business_street_address).to eq("456 Updated Business Lane")
        expect(compliance_info.business_tax_id).to eq("000000000")
      end
      it "requires a legacy LLC to choose its member count before saving" do
        previous_info = @user.alive_user_compliance_info
        legacy_info = previous_info.dup
        legacy_info.business_type = UserComplianceInfo::BusinessTypes::LLC
        ActiveRecord::Base.transaction do
          previous_info.mark_deleted!
          legacy_info.save!
        end

        visit settings_payments_path
        expect(page).to have_select("Type", selected: "Select a type")
        expect(page).to have_text("Your saved type is no longer offered. Choose a new one before saving.")
        click_on("Update settings")
        expect(page).to have_text("Please complete the required fields below: Type.")
        expect(@user.reload.alive_user_compliance_info.business_type).to eq("llc")

        select "LLC (multi-member)", from: "Type"
        click_on("Update settings")
        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(@user.reload.alive_user_compliance_info.business_type).to eq("multi_member_llc")
        expect(@user.alive_user_compliance_info.business_tax_id).to eq("000000000")
      end
    end

    describe "CA corporation requiring company registration verification document" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Canada"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
        expect(@user.active_bank_account).to be nil
        expect(@user.stripe_account).to be nil
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        choose "Business"

        fill_in("Legal business name", with: "CA Pvt Corp")
        select("Private Corporation", from: "Type")
        find_field("Address", match: :first).set("address_full_match")
        find_field("City", match: :first).set("Toronto")
        find_field("Province", match: :first).select("Ontario")
        find_field("Postal code", match: :first).set("M4C 1T2")
        fill_in("Business phone number", with: "5052426789")
        fill_in("Business Number (BN)", with: "111111111")

        fill_in("First name", with: "CA")
        fill_in("Last name", with: "Creator")
        all('select[id$="creator-country"]').last.select("Canada")
        all('input[id$="creator-street-address"]').last.set("address_full_match")
        all('input[id$="creator-city"]').last.set("Toronto")
        all('select[id$="creator-province"]').last.select("Ontario")
        all('input[id$="creator-zip-code"]').last.set("M4C 1T2")
        fill_in("Phone number", with: "5052429876")
        fill_in("Social Insurance Number", with: "111111111")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "CA Pvt Corp")
        fill_in("Transit #", with: "11000")
        fill_in("Institution #", with: "000")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in CAD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Transit and institution #")

        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.is_business).to be true
        expect(compliance_info.business_name).to eq("CA Pvt Corp")
        expect(compliance_info.business_street_address).to eq("address_full_match")
        expect(compliance_info.business_city).to eq("Toronto")
        expect(compliance_info.business_state).to eq("ON")
        expect(compliance_info.business_country).to eq("Canada")
        expect(compliance_info.business_zip_code).to eq("M4C 1T2")
        expect(compliance_info.business_phone).to eq("+15052426789")
        expect(compliance_info.business_type).to eq("private_corporation")
        expect(compliance_info.business_tax_id).to eq("111111111")
        expect(compliance_info.first_name).to eq("CA")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Toronto")
        expect(compliance_info.state).to eq("ON")
        expect(compliance_info.country).to eq("Canada")
        expect(compliance_info.zip_code).to eq("M4C 1T2")
        expect(compliance_info.phone).to eq("+15052429876")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.routing_number).to eq("11000-000")
        expect(@user.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.stripe_account.charge_processor_merchant_id).to be_present

        create(:user_compliance_info_request, user: @user, field_needed: UserComplianceInfoFields::Business::COMPANY_REGISTRATION_VERIFICATION)

        visit settings_payments_path
        expect(page).to have_section("Account status")
        expect(page).not_to have_status(text: "Your identity has been verified!")
      end
    end

    it "just shows payment address to a US creator with a payment address setup" do
      @user.update(payment_address: "barny@paypal.com")
      visit settings_payments_path
      expect(page).to have_field("PayPal Email")
      expect(page).to have_selector("dd", text: "10% + 50¢ Gumroad fee + 2.9% + 30¢ processing fee")
    end

    it "warns a Zambian creator that PayPal cannot receive payouts there" do
      old_user_compliance_info = @user.alive_user_compliance_info
      new_user_compliance_info = old_user_compliance_info.dup
      new_user_compliance_info.country = "Zambia"
      ActiveRecord::Base.transaction do
        old_user_compliance_info.mark_deleted!
        new_user_compliance_info.save!
      end

      visit settings_payments_path

      expect(page).to have_field("PayPal Email")
      expect(page).to have_content("PayPal does not let accounts registered in Zambia receive money")
      expect(page).to have_content("bank payouts are not available there either")
    end

    # Zambia used to be the only country this warning knew about. Syria is the regression guard: it
    # is equally rail-less and must be named by the same copy path.
    it "warns a Syrian creator with the same copy, naming their own country" do
      old_user_compliance_info = @user.alive_user_compliance_info
      new_user_compliance_info = old_user_compliance_info.dup
      new_user_compliance_info.country = "Syria"
      ActiveRecord::Base.transaction do
        old_user_compliance_info.mark_deleted!
        new_user_compliance_info.save!
      end

      visit settings_payments_path

      expect(page).to have_field("PayPal Email")
      expect(page).to have_content("PayPal does not let accounts registered in Syrian Arab Republic receive money")
      expect(page).to have_content("bank payouts are not available there either")
    end

    it "does not show the no-payout-rail warning to creators in other countries" do
      @user.update(payment_address: "barny@paypal.com")
      visit settings_payments_path

      expect(page).to have_field("PayPal Email")
      expect(page).to_not have_content("receive money, so a payout to one will fail")
    end

    it "allows US creator to switch to ACH" do
      @user.update(payment_address: "barny@paypal.com")
      visit settings_payments_path
      click_on "Set up direct deposit"
      expect(page).to_not have_field("PayPal Email")
    end

    it "explains why direct deposit is unavailable for an India creator who cannot complete bank setup" do
      @user.update!(payment_address: "barny@paypal.com")
      old_user_compliance_info = @user.alive_user_compliance_info
      new_user_compliance_info = old_user_compliance_info.dup
      new_user_compliance_info.country = "India"
      ActiveRecord::Base.transaction do
        old_user_compliance_info.mark_deleted!
        new_user_compliance_info.save!
      end

      visit settings_payments_path

      expect(page).to have_field("PayPal Email")
      expect(page).to_not have_button("Switch to direct deposit", disabled: :all)
      expect(page).to_not have_button("Set up direct deposit", disabled: :all)
      expect(page).to have_content("Switching to direct deposit is unavailable because new bank payout accounts cannot be set up in India.")
    end

    it "keeps the creator on PayPal payouts if the bank account info is not entered" do
      @user.update!(payment_address: "paypal-gr-integspecs@gumroad.com")

      visit settings_payments_path
      click_on "Set up direct deposit"
      expect(page).to_not have_field("PayPal Email")
      expect(page).to have_field("Pay to the order of")
      expect(@user.reload.payment_address).to eq("paypal-gr-integspecs@gumroad.com")

      refresh
      expect(page).to have_field("PayPal Email")
      expect(page).to_not have_field("Pay to the order of")

      click_on "Set up direct deposit"
      expect(page).to_not have_field("PayPal Email")
      fill_in("First name", with: "barnabas")
      fill_in("Last name", with: "barnabastein")
      fill_in("Address", with: "address_full_match")
      fill_in("City", with: "barnabasville")
      select("California", from: "State")
      fill_in("ZIP code", with: "12345")
      fill_in("Phone number", with: "(502) 254-1982")
      fill_in("Pay to the order of", with: "barnabas ngagy")
      fill_in("Routing number", with: "110000000")
      fill_in("Account number", with: "000123456789")
      fill_in("Confirm account number", with: "000123456789")
      select("1", from: "Day")
      select("January", from: "Month")
      select("1980", from: "Year")
      fill_in("Last 4 digits of SSN", with: "1235")
      click_on("Update settings")
      expect(page).to have_alert(text: "Thanks! You're all set.")

      refresh
      expect(page).to_not have_field("PayPal Email")
      expect(page).to have_field("Pay to the order of")
      expect(@user.reload.payment_address).to eq("")
      expect(@user.active_bank_account).to_not be nil
    end

    it "does not allow creator to save payout info unless confirmed email is present" do
      @user.unconfirmed_email = @user.email
      @user.email = nil
      @user.save!(validate: false)

      visit settings_payments_path
      fill_in("First name", with: "barnabas")
      fill_in("Last name", with: "barnabastein")
      fill_in("Address", with: "address_full_match")
      fill_in("City", with: "barnabasville")
      select("California", from: "State")
      fill_in("ZIP code", with: "12345")
      fill_in("Phone number", with: "5022541982")
      fill_in("Pay to the order of", with: "barnabas ngagy")
      fill_in("Routing number", with: "110000000")
      fill_in("Account number", with: "000123456789")
      fill_in("Confirm account number", with: "000123456789")
      select("1", from: "Day")
      select("January", from: "Month")
      select("1980", from: "Year")
      fill_in("Last 4 digits of SSN", with: "1235")
      click_on("Update settings")
      expect(page).to have_status(text: "You have to confirm your email address before you can do that.")
      expect(@user.reload.user_compliance_infos.count).to eq(1)
      expect(@user.reload.alive_user_compliance_info.first_name).not_to eq("barnabas")

      @user.confirm
      click_on("Update settings")
      expect(page).to have_alert(text: "Thanks! You're all set.")
      expect(@user.reload.user_compliance_infos.count).to eq(2)
      expect(@user.reload.alive_user_compliance_info.first_name).to eq("barnabas")
    end

    describe "update country" do
      before do
        create(:ach_account_stripe_succeed, user: @user)
        create(:user_compliance_info, user: @user)
        create(:merchant_account, user: @user, charge_processor_merchant_id: "acct_12345", country: "US", currency: "usd")
        @update_country = "United Kingdom"
      end

      it "shows confirmation modal and updates the country if confirmed" do
        visit settings_payments_path
        expect(find(:select, "Country")).not_to have_selector(:option, "Cuba")
        expect(find(:select, "Country")).not_to have_selector(:option, "Syrian Arab Republic")
        select(@update_country, from: "Country")

        within_modal do
          expect(page).to have_content "Confirm country change"
          expect(page).to have_content "Your payout and identity details are tied to your country, so changing it clears your bank account, name, date of birth and address."
          expect(page).to have_content "You are about to change your country. Please click \"Confirm\" to continue."
          expect(page).to have_button "Cancel"
          expect(page).to have_button "Confirm"
          click_on "Confirm"
        end
        wait_for_ajax
        expect(flash_message).to eq("Country changed to United Kingdom.")
      end

      # The reported bug: the page is one form with one save button, so a seller who corrects
      # their country and enters their bank details in the same pass gets only the country
      # change. That used to be reported as a plain success, leaving the seller to conclude the
      # bank account had saved when no BankAccount row was ever created (issue #1411).
      it "says the bank details were not saved when they were entered in the same save" do
        visit settings_payments_path
        click_on "Add bank account" if has_button?("Add bank account", wait: 0)
        click_on "Change account" if has_button?("Change account", wait: 0)
        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("Routing number", with: "110000000")
        fill_in("Account number", with: "000123456789")
        fill_in("Confirm account number", with: "000123456789")
        select(@update_country, from: "Country")

        within_modal { click_on "Confirm" }
        wait_for_ajax

        expect(page).to have_css("form [role='alert']", text: "Your country is now United Kingdom. We didn’t save your other changes.")
        expect(page).to have_content("Enter your payout and personal details again. Then select Update settings.")
        expect(page).to have_no_css("[data-testid='toast-alert']", visible: true)
        expect(@user.reload.active_bank_account).to be_nil
      end

      context "when creator has balance" do
        it "shows confirmation modal for creator" do
          balance = create(:balance,
                           user: @user,
                           merchant_account_id: @user.stripe_account.id,
                           currency: "usd",
                           amount_cents: 123_45,
                           holding_currency: "usd",
                           holding_amount_cents: 123_45)
          stub_const("GUMROAD_ADMIN_ID", create(:admin_user).id)

          visit settings_payments_path
          select(@update_country, from: "Country")

          within_modal do
            expect(page).to have_content "Confirm country change"
            expect(page).to have_content "Due to limitations with our payments provider, switching your country to #{@update_country} means that you will have to forfeit your remaining balance of #{@user.formatted_balance_to_forfeit(:country_change)}"
            expect(page).to have_content "Please confirm that you're okay forfeiting your balance by typing \"I understand\" below and clicking Confirm."
            fill_in "I understand", with: "I understand"
            click_on "Confirm"
          end

          wait_for_ajax
          expect(flash_message).to eq("Country changed to United Kingdom.")
          expect(balance.reload.unpaid?).to be false
          expect(balance.forfeited?).to be true
          expect(@user.reload.credits.last).to be nil
        end
      end
    end

    describe "switch from bank payouts to PayPal" do
      before do
        create(:ach_account_stripe_succeed, user: @user)
        create(:user_compliance_info_uae, user: @user)
        create(:merchant_account, user: @user, charge_processor_merchant_id: "acct_1234", country: "AE", currency: "aed")
      end

      context "creator does not have balance that needs to be forfeited" do
        it "does not show the confirmation modal and updates the payout method" do
          visit settings_payments_path
          choose "PayPal"

          fill_in("First name", with: "barnabas")
          fill_in("Last name", with: "barnabastein")
          fill_in("Address", with: "address_full_match")
          fill_in("City", with: "barnabasville")
          select("Abu Dhabi", from: "Province")
          fill_in("Phone number", with: "98765432")
          fill_in("Postal code", with: "51133")

          select("1", from: "Day")
          select("January", from: "Month")
          select("1980", from: "Year")
          select("India", from: "Nationality")
          change_masked_tax_field("Emirates ID")
          fill_in("Emirates ID", with: "000000000000000")

          expect(page).to have_status(text: "PayPal payouts have a 2% payout fee.")
          fill_in("PayPal Email", with: "uaecr@gumroad.com")

          click_on("Update settings")

          wait_for_ajax
          expect(page).to have_alert(text: "Thanks! You're all set.")
          expect(@user.reload.stripe_account).to be nil
          expect(@user.active_bank_account).to be nil
          expect(@user.payment_address).to eq "uaecr@gumroad.com"
        end
      end

      context "when creator has balance that needs to be forfeited" do
        it "shows confirmation modal and updates the payout method if confirmed" do
          balance = create(:balance,
                           user: @user,
                           merchant_account_id: @user.stripe_account.id,
                           currency: "usd",
                           amount_cents: 123_45,
                           holding_currency: "aed",
                           holding_amount_cents: 150_00)
          stub_const("GUMROAD_ADMIN_ID", create(:admin_user).id)

          visit settings_payments_path
          choose "PayPal"

          fill_in("First name", with: "barnabas")
          fill_in("Last name", with: "barnabastein")
          fill_in("Address", with: "address_full_match")
          fill_in("City", with: "barnabasville")
          select("Abu Dhabi", from: "Province")
          fill_in("Phone number", with: "98765432")
          fill_in("Postal code", with: "51133")

          select("1", from: "Day")
          select("January", from: "Month")
          select("1980", from: "Year")
          select("India", from: "Nationality")
          change_masked_tax_field("Emirates ID")
          fill_in("Emirates ID", with: "000000000000000")

          expect(page).to have_status(text: "PayPal payouts have a 2% payout fee.")
          fill_in("PayPal Email", with: "uaecr@gumroad.com")

          click_on("Update settings")

          within_modal do
            expect(page).to have_content "Confirm payout method change"
            expect(page).to have_content "You will forfeit your existing balance of #{@user.formatted_balance_to_forfeit(:payout_method_change)}"
            expect(page).to have_content "Please confirm that you understand by typing \"I understand\" below and clicking Confirm."
            click_on "Cancel"
          end

          expect(page).not_to have_content "Confirm payout method change"
          click_on("Update settings")

          within_modal do
            expect(page).to have_content "Confirm payout method change"
            expect(page).to have_content "You will forfeit your existing balance of #{@user.formatted_balance_to_forfeit(:payout_method_change)}"
            expect(page).to have_content "Your bank account #{@user.active_bank_account.account_number_visual} will also be removed from your payout settings."
            expect(page).to have_content "Please confirm that you understand by typing \"I understand\" below and clicking Confirm."
            expect(page).to have_button("Confirm", disabled: true)
            fill_in "I understand", with: "I understand"
            click_on "Confirm"
          end

          wait_for_ajax
          expect(page).to have_alert(text: "Thanks! You're all set.")
          expect(@user.reload.stripe_account).to be nil
          expect(@user.active_bank_account).to be nil
          expect(@user.payment_address).to eq "uaecr@gumroad.com"
          expect(balance.reload.unpaid?).to be false
          expect(balance.reload.forfeited?).to be true
          expect(@user.reload.credits.last).to be nil
        end
      end
    end

    it "does not show a confirmation banner if a user's account details are in good standing" do
      @user.mark_compliant!(author_id: @user.id)

      visit settings_payments_path

      expect(page).not_to have_alert(text: "Please confirm your payout account.", exact: false)
    end

    describe "Brazilian creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Brazil"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "prevents saving incomplete information" do
        visit settings_payments_path

        expect(page).to_not have_alert

        click_on("Update settings")
        expect(page).to_not have_alert(text: "Thanks! You're all set.")
        expect(find_field("PayPal Email")["aria-invalid"]).to eq "true"

        fill_in("PayPal Email", with: "valid@gumroad.com")
        click_on("Update settings")
        expect(page).to_not have_alert(text: "Thanks! You're all set.")
        expect(find_field("First name")["aria-invalid"]).to eq "true"

        fill_in("First name", with: "barnabas")
        click_on("Update settings")
        expect(page).to_not have_alert(text: "Thanks! You're all set.")
        expect(find_field("Last name")["aria-invalid"]).to eq "true"

        fill_in("Last name", with: "barnabastein")
        click_on("Update settings")
        expect(page).to_not have_alert(text: "Thanks! You're all set.")
        expect(find_field("Address")["aria-invalid"]).to eq "true"

        fill_in("Address", with: "address_full_match")
        click_on("Update settings")
        expect(page).to_not have_alert(text: "Thanks! You're all set.")
        expect(find_field("City")["aria-invalid"]).to eq "true"

        fill_in("City", with: "barnabasville")
        click_on("Update settings")
        expect(page).to_not have_alert(text: "Thanks! You're all set.")
        expect(find_field("Postal code")["aria-invalid"]).to eq "true"

        fill_in("Postal code", with: "12345")
        click_on("Update settings")
        expect(page).to_not have_alert(text: "Thanks! You're all set.")
        expect(find_field("Phone number")["aria-invalid"]).to eq "true"
        expect(page).to have_status(text: "Please enter your full phone number, starting with a \"+\" and your country code.")

        fill_in("Phone number", with: "5022541982")
        click_on("Update settings")
        expect(page).to_not have_alert(text: "Thanks! You're all set.")
        expect(find_field("Day")["aria-invalid"]).to eq "true"

        select("1", from: "Day")
        click_on("Update settings")
        expect(page).to_not have_alert(text: "Thanks! You're all set.")
        expect(find_field("Month")["aria-invalid"]).to eq "true"

        select("January", from: "Month")
        click_on("Update settings")
        expect(page).to_not have_alert(text: "Thanks! You're all set.")
        expect(find_field("Year")["aria-invalid"]).to eq "true"

        select("1980", from: "Year")
        click_on("Update settings")
        expect(page).to_not have_alert(text: "Thanks! You're all set.")
        expect(find_field("State")["aria-invalid"]).to eq "true"
        expect(page).to have_status(text: "Please select a valid state or province.")

        select("Rio de Janeiro", from: "State")
        click_on("Update settings")
        expect(page).to have_alert(text: "Thanks! You're all set.")
      end

      it "allows the (non-US based) creator to enter their kyc and paypal email address and it'll save it properly" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "5022541982")
        fill_in("Postal code", with: "12345")
        select("Rio de Janeiro", from: "State")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("PayPal Email", with: "valid@gumroad.com")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("12345")
        expect(compliance_info.phone).to eq("+555022541982")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.payment_address).to eq("valid@gumroad.com")
        expect(@user.reload.active_bank_account).to be nil
      end

      it "allows saving a P.O. Box address" do
        visit settings_payments_path

        fill_in "PayPal Email", with: "creator@example.com"
        fill_in "First name", with: "John"
        fill_in "Last name", with: "Doe"
        fill_in "Address", with: "P.O. Box 123, Tokyo central hall"
        fill_in "City", with: "Tokyo"
        fill_in "Postal code", with: "12345"
        fill_in "Phone number", with: "5022541982"
        select("São Paulo", from: "State")
        select("1", from: "Day")
        select("January", from: "Month")
        select("1990", from: "Year")
        expect do
          click_on "Update settings"
          wait_for_ajax
          expect(page).to have_alert(text: "Thanks! You're all set.")
        end.to change { @user.alive_user_compliance_info.reload.street_address }.to("P.O. Box 123, Tokyo central hall")
      end

      describe "BR business" do
        before do
          old_user_compliance_info = @user.alive_user_compliance_info
          new_user_compliance_info = old_user_compliance_info.dup
          new_user_compliance_info.country = "Brazil"
          ActiveRecord::Base.transaction do
            old_user_compliance_info.mark_deleted!
            new_user_compliance_info.save!
          end
          expect(@user.active_bank_account).to be nil
          expect(@user.stripe_account).to be nil
        end

        it "allows to enter PayPal address" do
          visit settings_payments_path

          choose "Business"

          fill_in("Legal business name", with: "BR LLC")
          select("Sole Proprietorship", from: "Type")
          find_field("Address", match: :first).set("address_full_match")
          find_field("City", match: :first).set("Curitiba")
          all('select[id$="business-state"]').last.select("Paraná")
          find_field("Postal code", match: :first).set("81010-250")
          fill_in("Business phone number", with: "5022541982")

          fill_in("First name", with: "Brazilian")
          fill_in("Last name", with: "Creator")
          all('select[id$="creator-country"]').last.select("Brazil")
          all('input[id$="creator-street-address"]').last.set("address_full_match")
          all('input[id$="creator-city"]').last.set("Curitiba")
          all('select[id$="creator-state"]').last.select("Paraná")
          all('input[id$="creator-zip-code"]').last.set("81010-250")
          fill_in("Phone number", with: "5022541982")

          select("1", from: "Day")
          select("January", from: "Month")
          select("1980", from: "Year")

          fill_in("PayPal Email", with: "br@example.com")

          click_on("Update settings")

          expect(page).to have_alert(text: "Thanks! You're all set.")

          compliance_info = @user.alive_user_compliance_info
          expect(compliance_info.is_business).to be true
          expect(compliance_info.business_name).to eq("BR LLC")
          expect(compliance_info.business_street_address).to eq("address_full_match")
          expect(compliance_info.business_city).to eq("Curitiba")
          expect(compliance_info.business_state).to eq("PR")
          expect(compliance_info.business_country).to eq("Brazil")
          expect(compliance_info.business_zip_code).to eq("81010-250")
          expect(compliance_info.business_phone).to eq("+555022541982")
          expect(compliance_info.business_type).to eq("sole_proprietorship")
          expect(compliance_info.first_name).to eq("Brazilian")
          expect(compliance_info.last_name).to eq("Creator")
          expect(compliance_info.street_address).to eq("address_full_match")
          expect(compliance_info.city).to eq("Curitiba")
          expect(compliance_info.state).to eq("PR")
          expect(compliance_info.country).to eq("Brazil")
          expect(compliance_info.zip_code).to eq("81010-250")
          expect(compliance_info.phone).to eq("+555022541982")
          expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
          expect(@user.reload.payment_address).to eq("br@example.com")
        end
      end
    end

    describe "EU creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Germany"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "5022541982")
        fill_in("Postal code", with: "1234")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("IBAN", with: "DE89370400440532013000")
        fill_in("Confirm IBAN", with: "DE89370400440532013000")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in EUR.")

        click_on("Update settings")
        expect(page).to have_content("We couldn't verify the postal code you entered for Germany. Please double-check it — but if you're sure it's correct (for example, a newly built address), you don't need to do anything. New postal codes can take a few days to a few weeks to reach our payment partner's records, so we'll automatically re-check yours once a week for up to #{RetryStripeRejectedPayoutSetupsJob::RETRY_WINDOW_WEEKS} weeks, and only reach out if we still can't verify it.")

        fill_in("Postal code", with: "01067")
        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("01067")
        expect(compliance_info.phone).to eq("+495022541982")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("DE89370400440532013000")
      end
    end

    describe "HK creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Hong Kong"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "98761234")
        fill_in("Postal code", with: "12345")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")
        fill_in("Hong Kong ID Number", with: "000000000")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("Clearing Code", with: "110")
        fill_in("Branch code", with: "000")
        fill_in("Account #", with: "000123456")
        fill_in("Confirm account #", with: "000123456")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in HKD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Clearing and branch code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("12345")
        expect(compliance_info.phone).to eq("+85298761234")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456")
      end
    end

    describe "CA business" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Canada"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
        expect(@user.active_bank_account).to be nil
        expect(@user.stripe_account).to be nil
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        choose "Business"

        fill_in("Legal business name", with: "CA LLC")
        select("Private Partnership", from: "Type")
        find_field("Address", match: :first).set("address_full_match")
        find_field("City", match: :first).set("Toronto")
        all('select[id$="business-province"]').last.select("Ontario")
        find_field("Postal code", match: :first).set("M4C 1T2")
        fill_in("Business phone number", with: "5052426789")
        fill_in("Business Number (BN)", with: "000000000")

        fill_in("First name", with: "Canadian")
        fill_in("Last name", with: "Manager")
        all('select[id$="creator-country"]').last.select("Canada")
        all('input[id$="creator-street-address"]').last.set("address_full_match")
        all('input[id$="creator-city"]').last.set("Toronto")
        all('select[id$="creator-province"]').last.select("Ontario")
        all('input[id$="creator-zip-code"]').last.set("M4C 1T2")
        fill_in("Phone number", with: "5052426789")
        fill_in("Social Insurance Number", with: "000000000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "CA LLC")
        fill_in("Transit #", with: "110000")
        fill_in("Institution #", with: "000")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in CAD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Transit and institution #")

        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.is_business).to be true
        expect(compliance_info.business_name).to eq("CA LLC")
        expect(compliance_info.business_street_address).to eq("address_full_match")
        expect(compliance_info.business_city).to eq("Toronto")
        expect(compliance_info.business_state).to eq("ON")
        expect(compliance_info.business_country).to eq("Canada")
        expect(compliance_info.business_zip_code).to eq("M4C 1T2")
        expect(compliance_info.business_phone).to eq("+15052426789")
        expect(compliance_info.business_type).to eq("private_partnership")
        expect(compliance_info.business_tax_id).to eq("000000000")
        expect(compliance_info.first_name).to eq("Canadian")
        expect(compliance_info.last_name).to eq("Manager")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Toronto")
        expect(compliance_info.state).to eq("ON")
        expect(compliance_info.country).to eq("Canada")
        expect(compliance_info.zip_code).to eq("M4C 1T2")
        expect(compliance_info.phone).to eq("+15052426789")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.routing_number).to eq("11000-000")
        expect(@user.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.stripe_account.charge_processor_merchant_id).to be_present
      end
    end

    describe "SG creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Singapore"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "98761234")
        fill_in("Postal code", with: "546080")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")
        # Must be a real NRIC/FIN shape (letter + 7 digits + letter) — the save path now
        # rejects letterless values like "000000000" so sellers can't get stuck in a
        # Stripe verification loop with an ID Stripe will never match.
        fill_in("NRIC number / FIN", with: "S1234567D")
        select("India", from: "Nationality")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("Bank code", with: "1100")
        fill_in("Branch code", with: "000")
        fill_in("Account #", with: "000123456")
        fill_in("Confirm account #", with: "000123456")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in SGD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank and branch code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("546080")
        expect(compliance_info.phone).to eq("+6598761234")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456")
      end
    end

    describe "TH creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Thailand"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "987654321")
        fill_in("Postal code", with: "10169")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("Bank code", with: "999")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in THB.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("10169")
        expect(compliance_info.phone).to eq("+66987654321")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
      end
    end

    describe "BG creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Bulgaria"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path
        expect(page).to have_field("IBAN")

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "987654321")
        fill_in("Postal code", with: "1138")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("IBAN", with: "BG80BNBG96611020345678")
        fill_in("Confirm IBAN", with: "BG80BNBG96611020345678")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in EUR.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("1138")
        expect(compliance_info.phone).to eq("+359987654321")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("BG80BNBG96611020345678")
      end
    end

    describe "DK creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Denmark"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "98765432")
        fill_in("Postal code", with: "1050")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("IBAN", with: "DK5000400440116243")
        fill_in("Confirm IBAN", with: "DK5000400440116243")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in DKK.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("1050")
        expect(compliance_info.phone).to eq("+4598765432")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("DK5000400440116243")
      end
    end

    describe "HU creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Hungary"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "98765432")
        fill_in("Postal code", with: "1014")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("IBAN", with: "HU42117730161111101800000000")
        fill_in("Confirm IBAN", with: "HU42117730161111101800000000")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in HUF.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("1014")
        expect(compliance_info.phone).to eq("+3698765432")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("HU42117730161111101800000000")
      end
    end

    describe "KR creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Korea, Republic of"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "23123456")
        fill_in("Postal code", with: "10169")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("Bank code", with: "SGSEKRSLXXX")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in KRW.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("10169")
        expect(compliance_info.phone).to eq("+8223123456")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
      end

      it "allows to enter the 8-character SWIFT / BIC code a Korean bank publishes" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "23123456")
        fill_in("Postal code", with: "10169")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("Bank code", with: "NACFKRSE")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(@user.reload.active_bank_account.routing_number).to eq("NACFKRSE")
      end
    end

    describe "AE business" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "United Arab Emirates"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        choose "Bank Account"

        fill_in("Legal business name", with: "uae biz")
        select("LLC", from: "Type")
        find_field("Address", match: :first).set("address_full_match")
        find_field("City", match: :first).set("Dubai")
        find_field("Province", match: :first).select("Dubai")
        find_field("Postal code", match: :first).set("51133")
        fill_in("Business phone number", with: "98765432")
        fill_in("Company tax ID", with: "000000000")

        check "Same as business"
        fill_in("First name", with: "uae")
        fill_in("Last name", with: "creator")
        fill_in("Phone number", with: "98765432")
        select("India", from: "Nationality")
        change_masked_tax_field("Emirates ID")
        fill_in("Emirates ID", with: "000000000000000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "uae biz")
        fill_in("IBAN", with: "AE070331234567890123456")
        fill_in("Confirm IBAN", with: "AE070331234567890123456")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in AED.")
        expect(page).not_to have_content("Individual accounts from the UAE are not supported. Please use a business account.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("uae")
        expect(compliance_info.last_name).to eq("creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Dubai")
        expect(compliance_info.zip_code).to eq("51133")
        expect(compliance_info.phone).to eq("+97198765432")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("AE070331234567890123456")
      end

      it "sends Stripe all 15 digits of an Emirates ID typed with the dashes printed on the card" do
        visit settings_payments_path

        choose "Bank Account"

        fill_in("Legal business name", with: "uae biz")
        select("LLC", from: "Type")
        find_field("Address", match: :first).set("address_full_match")
        find_field("City", match: :first).set("Dubai")
        find_field("Province", match: :first).select("Dubai")
        find_field("Postal code", match: :first).set("51133")
        fill_in("Business phone number", with: "98765432")
        fill_in("Company tax ID", with: "000000000")

        check "Same as business"
        fill_in("First name", with: "uae")
        fill_in("Last name", with: "creator")
        fill_in("Phone number", with: "98765432")
        select("India", from: "Nationality")
        change_masked_tax_field("Emirates ID")
        fill_in("Emirates ID", with: "784-1990-1234567-1")
        expect(page).to have_field("Emirates ID", with: "784-1990-1234567-1")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "uae biz")
        fill_in("IBAN", with: "AE070331234567890123456")
        fill_in("Confirm IBAN", with: "AE070331234567890123456")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(@user.alive_user_compliance_info.individual_tax_id).to eq("784199012345671")
        expect(Stripe::Account).to have_received(:create_person)
          .with(anything, hash_including(id_number: "784199012345671", relationship: hash_including(representative: true)))
      end

      it "allows the creator to enter their business vat number and updates it on stripe connect account" do
        user = create(:user, username: nil, payment_address: nil)
        create(:user_compliance_info_uae_business, user:, birthday: Date.new(1901, 1, 2))
        create(:uae_bank_account, user:)
        create(:tos_agreement, user:)

        StripeMerchantAccountManager.create_account(user)
        expect(user.merchant_accounts.alive.count).to eq(1)
        expect(user.merchant_accounts.alive.last.charge_processor_merchant_id).to be_present

        create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Business::VAT_NUMBER)

        login_as user
        visit settings_payments_path
        expect(page).to have_section("Account status")
        expect(page).not_to have_status(text: "Your identity has been verified!")
      end

      it "allows the creator to use paypal payouts as an individual" do
        user = create(:user, username: nil, payment_address: nil)
        create(:user_compliance_info_uae_business, user:, birthday: Date.new(1901, 1, 2))
        create(:uae_bank_account, user:)
        create(:tos_agreement, user:)
        create(:merchant_account, user:)

        login_as user
        visit settings_payments_path
        choose "PayPal"

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        select("Abu Dhabi", from: "Province")
        fill_in("Phone number", with: "98765432")
        fill_in("Postal code", with: "51133")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")
        select("India", from: "Nationality")
        change_masked_tax_field("Emirates ID")
        fill_in("Emirates ID", with: "000000000000000")

        expect(page).to have_status(text: "PayPal payouts have a 2% payout fee.")
        fill_in("PayPal Email", with: "uaecr@gumroad.com")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        compliance_info = user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("51133")
        expect(compliance_info.phone).to eq("+97198765432")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(user.reload.payment_address).to eq("uaecr@gumroad.com")
      end
    end

    describe "AE individual" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "United Arab Emirates"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "keeps a typed or pasted Emirates ID whole, stores its 15 digits, and rejects a truncated one" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        select("Abu Dhabi", from: "Province")
        fill_in("Phone number", with: "98765432")
        fill_in("Postal code", with: "51133")
        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")
        select("India", from: "Nationality")
        fill_in("PayPal Email", with: "uaecr@example.com")

        change_masked_tax_field("Emirates ID")
        emirates_id = find_field("Emirates ID")
        ["784-1990-1234567-1", " 784 1990 1234567 1", "784-1990-1234567-1\u00a0"].each do |pasted|
          emirates_id.set("")
          emirates_id.click
          page.execute_script("document.execCommand('insertText', false, arguments[0])", pasted)
          expect(emirates_id.value).to eq(pasted)
        end

        emirates_id.set("784-1990-123456")
        click_on("Update settings")

        expect(page).to have_status(text: "Your Emirates ID must be 15 digits")
        expect(emirates_id["aria-invalid"]).to eq("true")

        emirates_id.set("784-1990-1234567-1")
        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(@user.alive_user_compliance_info.individual_tax_id).to eq("784199012345671")
      end

      it "allows entering KYC info and PayPal email" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        select("Abu Dhabi", from: "Province")
        fill_in("Phone number", with: "98765432")
        fill_in("Postal code", with: "51133")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")
        select("India", from: "Nationality")
        change_masked_tax_field("Emirates ID")
        fill_in("Emirates ID", with: "000000000000000")

        expect(page).to have_status(text: "PayPal payouts have a 2% payout fee.")
        fill_in("PayPal Email", with: "uaecr@gumroad.com")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("51133")
        expect(compliance_info.phone).to eq("+97198765432")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.payment_address).to eq("uaecr@gumroad.com")
      end

      it "does not show PayPal payout fee note if user is exempt" do
        @user.update!(paypal_payout_fee_waived: true)

        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        select("Abu Dhabi", from: "Province")
        fill_in("Phone number", with: "98765432")
        fill_in("Postal code", with: "51133")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")
        select("India", from: "Nationality")
        change_masked_tax_field("Emirates ID")
        fill_in("Emirates ID", with: "000000000000000")

        expect(page).not_to have_status(text: "PayPal payouts have a 2% payout fee.")
        fill_in("PayPal Email", with: "uaecr@gumroad.com")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("51133")
        expect(compliance_info.phone).to eq("+97198765432")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.payment_address).to eq("uaecr@gumroad.com")
      end
    end

    describe "IL creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Israel"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "98765432")
        fill_in("Postal code", with: "9103401")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("IBAN", with: "IL620108000000099999999")
        fill_in("Confirm IBAN", with: "IL620108000000099999999")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in ILS.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("9103401")
        expect(compliance_info.phone).to eq("+97298765432")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("IL620108000000099999999")
      end
    end

    describe "TT creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Trinidad and Tobago"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "8686230339")
        fill_in("Postal code", with: "150123")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("Bank code", with: "999")
        fill_in("Branch code", with: "00001")
        fill_in("Account #", with: "00567890123456789")
        fill_in("Confirm account #", with: "00567890123456789")
        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in TTD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank and branch code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("150123")
        expect(compliance_info.phone).to eq("+18686230339")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("00567890123456789")
      end
    end

    describe "PH creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Philippines"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "285272345")
        fill_in("Postal code", with: "1002")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        expect(page).to have_field("Bank Identifier Code (BIC)", placeholder: "BOPIPHMM")
        expect(page).to have_content("Your bank's 8 or 11 character SWIFT/BIC code, using letters and numbers.")
        fill_in("Bank Identifier Code (BIC)", with: "BCDEPHM1123")
        fill_in("Account #", with: "01567890123456789")
        fill_in("Confirm account #", with: "01567890123456789")
        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in PHP.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank Identifier Code (BIC)")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("1002")
        expect(compliance_info.phone).to eq("+63285272345")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("01567890123456789")
      end
    end

    describe "RO creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Romania"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "bucharest")
        fill_in("Phone number", with: "219876543")
        fill_in("Postal code", with: "010051")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("IBAN", with: "RO49AAAA1B31007593840000")
        fill_in("Confirm IBAN", with: "RO49AAAA1B31007593840000")
        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in RON.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("bucharest")
        expect(compliance_info.zip_code).to eq("010051")
        expect(compliance_info.phone).to eq("+40219876543")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("RO49AAAA1B31007593840000")
      end
    end

    describe "SE creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Sweden"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "stockholm")
        fill_in("Phone number", with: "98765432")
        fill_in("Postal code", with: "10465")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("IBAN", with: "SE3550000000054910000003")
        fill_in("Confirm IBAN", with: "SE3550000000054910000003")
        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in SEK.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("stockholm")
        expect(compliance_info.zip_code).to eq("10465")
        expect(compliance_info.phone).to eq("+4698765432")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("SE3550000000054910000003")
      end
    end

    describe "MX creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Mexico"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "mexico city")
        fill_in("Phone number", with: "9876543210")
        fill_in("Postal code", with: "01000")
        select("México", from: "State")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")
        fill_in("Personal RFC", with: "0000000000000")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("Account number", with: "000000001234567897")
        fill_in("Confirm account number", with: "000000001234567897")
        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in MXN.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("mexico city")
        expect(compliance_info.state).to eq("MEX")
        expect(compliance_info.zip_code).to eq("01000")
        expect(compliance_info.phone).to eq("+529876543210")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(compliance_info.individual_tax_id).to eq("0000000000000")
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000000001234567897")
      end
    end

    describe "CO creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Colombia"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "3234567890")
        fill_in("Postal code", with: "411088")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        select("Checking", from: "Account Type")
        fill_in("Bank Code", with: "060")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")
        # Six digits: the shortest Cédula de Ciudadanía or Cédula de Extranjería number Stripe
        # accepts for Colombia.
        fill_in("Cédula de Ciudadanía (CC) or Cédula de Extranjería (CE)", with: "482913")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in COP.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.individual_tax_id).to eq("482913")
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("411088")
        expect(compliance_info.phone).to eq("+573234567890")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.reload.active_bank_account.send(:routing_number)).to eq("060")
        expect(@user.reload.active_bank_account.send(:account_type)).to eq("checking")
      end
    end

    describe "AR creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Argentina"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "1148111414")
        fill_in("Postal code", with: "1001")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")
        fill_in("CUIL", with: "00-00000000-0")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("Account number", with: "0110000600000000000000")
        fill_in("Confirm account number", with: "0110000600000000000000")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in ARS.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("1001")
        expect(compliance_info.phone).to eq("+541148111414")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("0110000600000000000000")
      end
    end

    describe "PE creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Peru"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "14213365")
        fill_in("Postal code", with: "1001")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")
        fill_in("DNI number", with: "00000000-0")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        select("Savings", from: "Account Type")
        fill_in("Account number", with: "99934500012345670024")
        fill_in("Confirm account number", with: "99934500012345670024")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in PEN.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("1001")
        expect(compliance_info.phone).to eq("+5114213365")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("99934500012345670024")
        expect(@user.reload.active_bank_account.account_type).to eq("savings")
      end
    end

    describe "Norwegian creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Norway"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Norwegian")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Oslo")
        fill_in("Phone number", with: "42133657")
        fill_in("Postal code", with: "0139")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Norwegian Creator")
        fill_in("IBAN", with: "NO9386011117947")
        fill_in("Confirm IBAN", with: "NO9386011117947")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in NOK.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Norwegian")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Oslo")
        expect(compliance_info.zip_code).to eq("0139")
        expect(compliance_info.phone).to eq("+4742133657")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("NO9386011117947")
      end
    end

    describe "IE creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Ireland"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        select("Carlow", from: "County")
        fill_in("Phone number", with: "16798705")
        fill_in("Postal code", with: "D02 NX03")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("IBAN", with: "IE29AIBK93115212345678")
        fill_in("Confirm IBAN", with: "IE29AIBK93115212345678")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in EUR.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.state).to eq("CW")
        expect(compliance_info.zip_code).to eq("D02 NX03")
        expect(compliance_info.phone).to eq("+35316798705")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("IE29AIBK93115212345678")
      end
    end
    describe "Liechtenstein creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Liechtenstein"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Liechtenstein")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Vaduz")
        fill_in("Phone number", with: "601234567")
        fill_in("Postal code", with: "0139")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Liechtenstein Creator")
        fill_in("IBAN", with: "LI0508800636123378777")
        fill_in("Confirm IBAN", with: "LI0508800636123378777")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in CHF.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Liechtenstein")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Vaduz")
        expect(compliance_info.zip_code).to eq("0139")
        expect(compliance_info.phone).to eq("+423601234567")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.routing_number).to be nil
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("LI0508800636123378777")
      end
    end

    describe "ID creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Indonesia"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "98761234")
        fill_in("Postal code", with: "000000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("Bank code", with: "000")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in IDR.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("000000")
        expect(compliance_info.phone).to eq("+6298761234")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
      end

      it "collects the state Stripe asks for, sends it to Stripe, and keeps it after a reload" do
        state_request = create(:user_compliance_info_request, user: @user, field_needed: UserComplianceInfoFields::Individual::Address::STATE)

        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Bandung")
        fill_in("State / region", with: "Jawa Barat")
        fill_in("Phone number", with: "98761234")
        fill_in("Postal code", with: "40111")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("Bank code", with: "000")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(@user.alive_user_compliance_info.state).to eq("Jawa Barat")
        expect(state_request.reload).to be_provided
        expect(Stripe::Account).to have_received(:create)
          .with(hash_including(individual: hash_including(address: hash_including(state: "Jawa Barat", country: "ID"))), anything)

        visit settings_payments_path

        expect(page).to have_field("State / region", with: "Jawa Barat")

        find_field("State / region").set("", clear: :backspace)
        expect(page).to have_field("State / region", with: "")
        fill_in("State / region", with: "Jawa Tengah")
        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(@user.alive_user_compliance_info.state).to eq("Jawa Tengah")

        visit settings_payments_path

        expect(page).to have_field("State / region", with: "Jawa Tengah")
      end

      it "collects the business and representative states Stripe asks an Indonesian company for" do
        create(:user_compliance_info_request, user: @user, field_needed: UserComplianceInfoFields::LegalEntity::Address::STATE)
        create(:user_compliance_info_request, user: @user, field_needed: UserComplianceInfoFields::Individual::Address::STATE)

        visit settings_payments_path

        choose "Business"

        fill_in("Legal business name", with: "PT Example")
        select("LLC", from: "Type")
        find_field("Address", match: :first).set("address_full_match")
        find_field("City", match: :first).set("Bandung")
        find('input[id$="business-state"]').set("Jawa Barat")
        find_field("Postal code", match: :first).set("40111")
        fill_in("Business phone number", with: "98761234")
        fill_in("Company tax ID", with: "000000000")

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        all('input[id$="creator-street-address"]').last.set("address_full_match")
        all('input[id$="creator-city"]').last.set("Surabaya")
        find('input[id$="creator-state"]').set("Jawa Timur")
        all('input[id$="creator-zip-code"]').last.set("60111")
        fill_in("Phone number", with: "98761234")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "PT Example")
        fill_in("Bank code", with: "000")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.is_business).to be true
        expect(compliance_info.business_state).to eq("Jawa Barat")
        expect(compliance_info.state).to eq("Jawa Timur")
        expect(@user.user_compliance_info_requests.requested.count).to eq(0)
        expect(Stripe::Account).to have_received(:create)
          .with(hash_including(company: hash_including(address: hash_including(state: "Jawa Barat", country: "ID"))), anything)
        expect(Stripe::Account).to have_received(:create_person)
          .with(anything, hash_including(address: hash_including(state: "Jawa Timur"), relationship: hash_including(representative: true)))

        visit settings_payments_path

        expect(find('input[id$="business-state"]').value).to eq("Jawa Barat")
        expect(find('input[id$="creator-state"]').value).to eq("Jawa Timur")

        find('input[id$="business-state"]').set("", clear: :backspace)
        find('input[id$="creator-state"]').set("", clear: :backspace)
        expect(find('input[id$="business-state"]').value).to eq("")
        expect(find('input[id$="creator-state"]').value).to eq("")
        find('input[id$="business-state"]').set("Jawa Tengah")
        find('input[id$="creator-state"]').set("Bali")
        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.business_state).to eq("Jawa Tengah")
        expect(compliance_info.state).to eq("Bali")

        visit settings_payments_path

        expect(find('input[id$="business-state"]').value).to eq("Jawa Tengah")
        expect(find('input[id$="creator-state"]').value).to eq("Bali")
      end
    end

    describe "CR creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Costa Rica"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "22212425")
        fill_in("Postal code", with: "10101")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("IBAN", with: "CR04010212367856709123")
        fill_in("Confirm IBAN", with: "CR04010212367856709123")
        fill_in("Tax Identification Number", with: "1234567890")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in CRC.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("10101")
        expect(compliance_info.phone).to eq("+50622212425")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("CR04010212367856709123")
      end
    end

    describe "SA creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Saudi Arabia"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "501234567")
        fill_in("Postal code", with: "10110")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("SWIFT / BIC Code", with: "RIBLSARIXXX")
        fill_in("IBAN", with: "SA4420000001234567891234")
        fill_in("Confirm IBAN", with: "SA4420000001234567891234")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in SAR.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("10110")
        expect(compliance_info.phone).to eq("+966501234567")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("SA4420000001234567891234")
        expect(@user.reload.active_bank_account.send(:routing_number)).to eq("RIBLSARIXXX")
      end
    end

    describe "CL creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Chile"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "944448531")
        fill_in("Postal code", with: "8320054")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("Bank code", with: "999")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")
        select("Checking", from: "Bank account type")
        fill_in("Rol Único Tributario (RUT)", with: "000000000")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in CLP.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("8320054")
        expect(compliance_info.phone).to eq("+56944448531")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.reload.active_bank_account.account_type).to eq("checking")
      end

      it "allows to enter savings bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "944448531")
        fill_in("Postal code", with: "8320054")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("Bank code", with: "999")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")
        select("Savings", from: "Bank account type")
        fill_in("Rol Único Tributario (RUT)", with: "000000000")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in CLP.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("8320054")
        expect(compliance_info.phone).to eq("+56944448531")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.reload.active_bank_account.account_type).to eq("savings")
      end
    end

    describe "ZA creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "South Africa"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "213456789")
        fill_in("Postal code", with: "10110")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("SWIFT / BIC Code", with: "FIRNZAJJ")
        fill_in("Account #", with: "000001234")
        fill_in("Confirm account #", with: "000001234")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in ZAR.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("10110")
        expect(compliance_info.phone).to eq("+27213456789")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000001234")
      end
    end

    describe "KE creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Kenya"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "117654321")
        fill_in("Postal code", with: "10110")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("SWIFT / BIC Code", with: "BARCKENXMDR")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in KES.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("10110")
        expect(compliance_info.phone).to eq("+254117654321")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
      end
    end

    describe "EG creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Egypt"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        choose "Bank Account"

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "9876543210")
        fill_in("Postal code", with: "10110")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("SWIFT / BIC Code", with: "NBEGEGCX331")
        fill_in("IBAN", with: "EG800002000156789012345180002")
        fill_in("Confirm IBAN", with: "EG800002000156789012345180002")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in EGP.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("10110")
        expect(compliance_info.phone).to eq("+209876543210")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("EG800002000156789012345180002")
      end

      it "allows to enter PayPal details" do
        visit settings_payments_path

        choose "PayPal"

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "9876543210")
        fill_in("Postal code", with: "10110")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        expect(page).to have_status(text: "PayPal payouts have a 2% payout fee.")
        fill_in("PayPal Email", with: "egycr@example.com")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("10110")
        expect(compliance_info.country).to eq("Egypt")
        expect(compliance_info.phone).to eq("+209876543210")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.payment_address).to eq("egycr@example.com")
        expect(@user.active_bank_account).to be nil
      end
    end

    describe "Bosnia and Herzegovina creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Bosnia and Herzegovina"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Bosnia and Herzegovina")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Sarajevo")
        fill_in("Phone number", with: "33123456")
        fill_in("Postal code", with: "71000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Bosnia and Herzegovina Creator")
        fill_in("SWIFT / BIC Code", with: "AAAABABAXXX")
        fill_in("IBAN", with: "BA095520001234567812")
        fill_in("Confirm IBAN", with: "BA095520001234567812")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in BAM.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Bosnia and Herzegovina")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Sarajevo")
        expect(compliance_info.zip_code).to eq("71000")
        expect(compliance_info.phone).to eq("+38733123456")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("BA095520001234567812")
        expect(@user.reload.active_bank_account.routing_number).to eq("AAAABABAXXX")
      end
    end

    describe "MA creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Morocco"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "537721072")
        fill_in("Postal code", with: "10020")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("SWIFT / BIC Code", with: "BANKMAMAXXX")
        fill_in("IBAN", with: "MA64011519000001205000534921")
        fill_in("Confirm IBAN", with: "MA64011519000001205000534921")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in MAD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("10020")
        expect(compliance_info.phone).to eq("+212537721072")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("MA64011519000001205000534921")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKMAMAXXX")
      end
    end

    describe "RS creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Serbia"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "113333011")
        fill_in("Postal code", with: "11000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("SWIFT / BIC Code", with: "TESTSERBXXX")
        fill_in("IBAN", with: "RS35105008123123123173")
        fill_in("Confirm IBAN", with: "RS35105008123123123173")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in RSD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("11000")
        expect(compliance_info.phone).to eq("+381113333011")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("RS35105008123123123173")
        expect(@user.reload.active_bank_account.routing_number).to eq("TESTSERBXXX")
      end
    end

    describe "KZ creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Kazakhstan"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        choose "Bank Account"

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Almaty")
        fill_in("Phone number", with: "7012345678")
        fill_in("Postal code", with: "050000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("SWIFT / BIC Code", with: "BANKKZKZXXX")
        fill_in("IBAN", with: "KZ221251234567890123")
        fill_in("Confirm IBAN", with: "KZ221251234567890123")

        fill_in("Individual identification number (IIN)", with: "000000000")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in KZT.")

        click_on("Update settings")

        expect(page).to have_content("Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Almaty")
        expect(compliance_info.zip_code).to eq("050000")
        expect(compliance_info.phone).to eq("+77012345678")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("KZ221251234567890123")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKKZKZXXX")
      end

      it "allows to enter PayPal details" do
        visit settings_payments_path

        choose "PayPal"

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "barnabasville")
        fill_in("Phone number", with: "9876543210")
        fill_in("Postal code", with: "10110")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        expect(page).to have_status(text: "PayPal payouts have a 2% payout fee.")
        fill_in("PayPal Email", with: "kzcr@example.com")

        click_on("Update settings")

        expect(page).to have_content("Thanks! You're all set.")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("barnabasville")
        expect(compliance_info.zip_code).to eq("10110")
        expect(compliance_info.country).to eq("Kazakhstan")
        expect(compliance_info.phone).to eq("+79876543210")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.payment_address).to eq("kzcr@example.com")
        expect(@user.active_bank_account).to be nil
      end
    end

    describe "EC creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Ecuador"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Quito")
        fill_in("Phone number", with: "991234567")
        fill_in("Postal code", with: "170102")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("SWIFT / BIC Code", with: "BANKECE1XXX")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in USD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Quito")
        expect(compliance_info.zip_code).to eq("170102")
        expect(compliance_info.phone).to eq("+593991234567")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKECE1XXX")
      end
    end

    describe "Antigua and Barbuda creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Antigua and Barbuda"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Antigua and Barbuda")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "AnB City")
        fill_in("Phone number", with: "2681234567")
        fill_in("Postal code", with: "43200")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Antigua and Barbuda Creator")
        fill_in("SWIFT / BIC Code", with: "BANKAGAGXYZ")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in XCD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Antigua and Barbuda")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("AnB City")
        expect(compliance_info.zip_code).to eq("43200")
        expect(compliance_info.phone).to eq("+12681234567")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKAGAGXYZ")
      end
    end

    describe "Tanzanian creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Tanzania"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Tanzanian")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Tanzania City")
        fill_in("Phone number", with: "201234567")
        fill_in("Postal code", with: "43200")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Tanzanian Creator")
        fill_in("SWIFT / BIC Code", with: "BANKTZTXXXX")
        fill_in("Account #", with: "0000123456789")
        fill_in("Confirm account #", with: "0000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in TZS.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Tanzanian")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Tanzania City")
        expect(compliance_info.zip_code).to eq("43200")
        expect(compliance_info.phone).to eq("+255201234567")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("0000123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKTZTXXXX")
      end
    end

    describe "Namibian creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Namibia"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Namibian")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Namibia City")
        fill_in("Phone number", with: "63123456")
        fill_in("Postal code", with: "43200")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Namibian Creator")
        fill_in("SWIFT / BIC Code", with: "BANKNANXXYZ")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in NAD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Namibian")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Namibia City")
        expect(compliance_info.zip_code).to eq("43200")
        expect(compliance_info.phone).to eq("+26463123456")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKNANXXYZ")
      end
    end

    describe "Albanian creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Albania"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Albanian")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Albania")
        fill_in("Phone number", with: "41234567")
        fill_in("Postal code", with: "43200")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Albanian Creator")
        fill_in("SWIFT / BIC Code", with: "BANKALTXXXX")
        fill_in("IBAN", with: "AL35202111090000000001234567")
        fill_in("Confirm IBAN", with: "AL35202111090000000001234567")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in ALL.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.reload.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Albanian")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Albania")
        expect(compliance_info.zip_code).to eq("43200")
        expect(compliance_info.phone).to eq("+35541234567")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.active_bank_account.send(:account_number_decrypted)).to eq("AL35202111090000000001234567")
        expect(@user.active_bank_account.routing_number).to eq("BANKALTXXXX")
      end
    end

    describe "Bahraini creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Bahrain"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Bahraini")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Bahrain")
        fill_in("Phone number", with: "66312345")
        fill_in("Postal code", with: "43200")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Bahraini Creator")
        fill_in("SWIFT / BIC Code", with: "BANKBHBMXYZ")
        fill_in("IBAN", with: "BH29BMAG1299123456BH00")
        fill_in("Confirm IBAN", with: "BH29BMAG1299123456BH00")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in BHD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Bahraini")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Bahrain")
        expect(compliance_info.zip_code).to eq("43200")
        expect(compliance_info.phone).to eq("+97366312345")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("BH29BMAG1299123456BH00")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKBHBMXYZ")
      end
    end

    describe "Rwandan creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Rwanda"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path
        fill_in("First name", with: "Rwandan")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Rwanda")
        fill_in("Phone number", with: "783123456")
        fill_in("Postal code", with: "112")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Rwandan Creator")
        fill_in("SWIFT / BIC", with: "BANKRWRWXXX")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in RWF.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Rwandan")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Rwanda")
        expect(compliance_info.zip_code).to eq("112")
        expect(compliance_info.phone).to eq("+250783123456")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKRWRWXXX")
      end
    end


    describe "Jordanian creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Jordan"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Jordanian")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Jordan")
        fill_in("Phone number", with: "799999999")
        fill_in("Postal code", with: "43200")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Jordanian Creator")
        fill_in("SWIFT / BIC Code", with: "BANKJOJOXXX")
        fill_in("IBAN", with: "JO32ABCJ0010123456789012345678")
        fill_in("Confirm IBAN", with: "JO32ABCJ0010123456789012345678")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in JOD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Jordanian")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Jordan")
        expect(compliance_info.zip_code).to eq("43200")
        expect(compliance_info.phone).to eq("+962799999999")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("JO32ABCJ0010123456789012345678")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKJOJOXXX")
      end
    end

    describe "Nigerian creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Nigeria"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Nigerian")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Nigeria")
        fill_in("Phone number", with: "2011234567")
        fill_in("Postal code", with: "43200")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Nigerian Creator")
        fill_in("SWIFT / BIC Code", with: "BANKNGLAXXX")
        fill_in("Account #", with: "1111111112")
        fill_in("Confirm account #", with: "1111111112")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in NGN.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Nigerian")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Nigeria")
        expect(compliance_info.zip_code).to eq("43200")
        expect(compliance_info.phone).to eq("+2342011234567")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("1111111112")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKNGLAXXX")
      end
    end

    describe "Azerbaijani creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Azerbaijan"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Azerbaijani")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Azerbaijan")
        fill_in("Phone number", with: "124980335")
        fill_in("Postal code", with: "43200")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Azerbaijani Creator")
        fill_in("Bank code", with: "200004")
        fill_in("Branch code", with: "200004")
        fill_in("IBAN", with: "AZ77ADJE12345678901234567890")
        fill_in("Confirm IBAN", with: "AZ77ADJE12345678901234567890")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in AZN.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank and branch code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Azerbaijani")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Azerbaijan")
        expect(compliance_info.zip_code).to eq("43200")
        expect(compliance_info.phone).to eq("+994124980335")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("AZ77ADJE12345678901234567890")
        expect(@user.reload.active_bank_account.routing_number).to eq("200004-200004")
      end
    end

    describe "Japanese creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Japan"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "rejects invalid kana characters" do
        visit settings_payments_path

        fill_in("First name", with: "japanese")
        fill_in("Last name", with: "creator")
        fill_in("First name / 名 (Kanji)", with: "日本語")
        fill_in("Last name / 姓 (Kanji)", with: "創造者")
        fill_in("First name / メイ (Kana)", with: "ニホンゴ")
        fill_in("Last name / セイ (Kana)", with: "ソウゾウシャ）")
        fill_in("Block / Building number", with: "1-1")
        fill_in("Block / Building number (Kana)", with: "イチノイチ")
        fill_in("Town/Cho-me (Kanji)", with: "日本語")
        fill_in("Town/Cho-me (Kana)", with: "ニホンゴ")
        select("東京都", from: "Prefecture")
        fill_in("Phone number", with: "987654321")
        fill_in("Postal code", with: "100-0000")
        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")
        fill_in("Pay to the order of", with: "japanese creator")
        fill_in("Bank code", with: "1100")
        fill_in("Branch code", with: "000")
        fill_in("Account #", with: "0001234")
        fill_in("Confirm account #", with: "0001234")

        click_on("Update settings")
        expect(page).to have_status(text: "Last name (Kana) may only contain katakana characters, spaces, dashes, and dots.")
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "japanese")
        fill_in("Last name", with: "creator")
        fill_in("First name / 名 (Kanji)", with: "日本語")
        fill_in("Last name / 姓 (Kanji)", with: "創造者")
        fill_in("First name / メイ (Kana)", with: "ニホンゴ")
        fill_in("Last name / セイ (Kana)", with: "ソウゾウシャ")
        fill_in("Block / Building number", with: "1-1")
        fill_in("Block / Building number (Kana)", with: "イチノイチ")
        fill_in("Town/Cho-me (Kanji)", with: "日本語")
        fill_in("Town/Cho-me (Kana)", with: "ニホンゴ")
        fill_in("City/Ward (Kanji)", with: "渋谷区")
        fill_in("City/Ward (Kana)", with: "シブヤク")
        select("東京都", from: "Prefecture")
        fill_in("Phone number", with: "987654321")
        fill_in("Postal code", with: "100-0000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "japanese creator")
        fill_in("Bank code", with: "1100")
        fill_in("Branch code", with: "000")
        fill_in("Account #", with: "0001234")
        fill_in("Confirm account #", with: "0001234")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in JPY.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank and branch code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("japanese")
        expect(compliance_info.last_name).to eq("creator")
        expect(compliance_info.first_name_kanji).to eq("日本語")
        expect(compliance_info.last_name_kanji).to eq("創造者")
        expect(compliance_info.first_name_kana).to eq("ニホンゴ")
        expect(compliance_info.last_name_kana).to eq("ソウゾウシャ")
        expect(compliance_info.building_number).to eq("1-1")
        expect(compliance_info.street_address_kanji).to eq("日本語")
        expect(compliance_info.street_address_kana).to eq("ニホンゴ")
        expect(compliance_info.city).to eq("渋谷区")
        expect(compliance_info.city_kana).to eq("シブヤク")
        expect(compliance_info.state).to eq("東京都")
        expect(compliance_info.zip_code).to eq("100-0000")
        expect(compliance_info.phone).to eq("+81987654321")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("0001234")
      end
    end

    describe "Japanese business creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Japan"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "rejects Japanese characters in legal business name" do
        visit settings_payments_path

        fill_in("First name", with: "japanese")
        fill_in("Last name", with: "creator")
        fill_in("First name / 名 (Kanji)", with: "日本語")
        fill_in("Last name / 姓 (Kanji)", with: "創造者")
        fill_in("First name / メイ (Kana)", with: "ニホンゴ")
        fill_in("Last name / セイ (Kana)", with: "ソウゾウシャ")
        fill_in("Block / Building number", with: "1-1")
        fill_in("Block / Building number (Kana)", with: "イチノイチ")
        fill_in("Town/Cho-me (Kanji)", with: "日本語")
        fill_in("Town/Cho-me (Kana)", with: "ニホンゴ")
        select("東京都", from: "Prefecture")
        fill_in("Phone number", with: "987654321")
        fill_in("Postal code", with: "100-0000")
        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        choose "Business"

        fill_in("Legal business name", with: "サクラショウテン", match: :first)
        select("LLC", from: "Type")
        fill_in("Business Name (Kanji)", with: "桜商店株式会社")
        fill_in("Legal Business Name (Kana)", with: "サクラショウテン")
        find(:fillable_field, id: /business-building-number$/).set("1-1")
        find(:fillable_field, id: /business-building-number-kana$/).set("イチノイチ")
        fill_in("Business town/Cho-me (Kanji)", with: "日本語")
        fill_in("Business town/Cho-me (Kana)", with: "ニホンゴ")
        find(:select, id: /business-prefecture/).select("東京都")
        fill_in("Business phone number", with: "987654321")

        fill_in("Pay to the order of", with: "japanese creator")
        fill_in("Bank code", with: "1100")
        fill_in("Branch code", with: "000")
        fill_in("Account #", with: "0001234")
        fill_in("Confirm account #", with: "0001234")

        click_on("Update settings")
        expect(page).to have_status(text: "Legal business name must be in romaji (latin characters) for Japanese accounts")
      end

      it "clears stale error message after fixing the field and resubmitting" do
        visit settings_payments_path

        fill_in("First name", with: "japanese")
        fill_in("Last name", with: "creator")
        fill_in("First name / 名 (Kanji)", with: "日本語")
        fill_in("Last name / 姓 (Kanji)", with: "創造者")
        fill_in("First name / メイ (Kana)", with: "ニホンゴ")
        fill_in("Last name / セイ (Kana)", with: "ソウゾウシャ")
        fill_in("Block / Building number", with: "1-1")
        fill_in("Block / Building number (Kana)", with: "イチノイチ")
        fill_in("Town/Cho-me (Kanji)", with: "日本語")
        fill_in("Town/Cho-me (Kana)", with: "ニホンゴ")
        select("東京都", from: "Prefecture")
        fill_in("Phone number", with: "987654321")
        fill_in("Postal code", with: "100-0000")
        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        choose "Business"

        fill_in("Legal business name", with: "サクラショウテン", match: :first)
        select("LLC", from: "Type")
        fill_in("Business Name (Kanji)", with: "桜商店株式会社")
        fill_in("Legal Business Name (Kana)", with: "サクラショウテン")
        find(:fillable_field, id: /business-building-number$/).set("1-1")
        find(:fillable_field, id: /business-building-number-kana$/).set("イチノイチ")
        fill_in("Business town/Cho-me (Kanji)", with: "日本語")
        fill_in("Business town/Cho-me (Kana)", with: "ニホンゴ")
        find(:select, id: /business-prefecture/).select("東京都")
        fill_in("Business phone number", with: "987654321")

        fill_in("Pay to the order of", with: "japanese creator")
        fill_in("Bank code", with: "1100")
        fill_in("Branch code", with: "000")
        fill_in("Account #", with: "0001234")
        fill_in("Confirm account #", with: "0001234")

        click_on("Update settings")
        expect(page).to have_status(text: "Legal business name must be in romaji (latin characters) for Japanese accounts")

        fill_in("Legal business name", with: "Sakura Shoten", match: :first)
        click_on("Update settings")
        expect(page).not_to have_status(text: "Legal business name must be in romaji (latin characters) for Japanese accounts")
      end
    end

    describe "GI creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Gibraltar"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "barnabas")
        fill_in("Last name", with: "barnabastein")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Gibraltar")
        fill_in("Phone number", with: "20079123")
        fill_in("Postal code", with: "GX11 1AA")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("Sort code", with: "10-88-00")
        fill_in("Account #", with: "00012345")
        fill_in("Confirm account #", with: "00012345")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in GBP.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("barnabas")
        expect(compliance_info.last_name).to eq("barnabastein")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Gibraltar")
        expect(compliance_info.zip_code).to eq("GX11 1AA")
        expect(compliance_info.phone).to eq("+35020079123")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("00012345")
        expect(@user.reload.active_bank_account.routing_number).to eq("10-88-00")
      end
    end


    describe "Botswana creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Botswana"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path
        fill_in("First name", with: "botswana")
        fill_in("Last name", with: "creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "gaborone")
        fill_in("Phone number", with: "71123456")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "botswana creator")
        fill_in("SWIFT / BIC Code", with: "BANKBWBWXXX")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in BWP.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("botswana")
        expect(compliance_info.last_name).to eq("creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("gaborone")
        expect(compliance_info.phone).to eq("+26771123456")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKBWBWXXX")
      end
    end


    describe "Uruguayan creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Uruguay"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "uruguayan")
        fill_in("Last name", with: "creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "montevideo")
        fill_in("Phone number", with: "9876543")
        fill_in("Postal code", with: "11000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "uruguayan creator")
        fill_in("Bank code", with: "999")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")
        fill_in("Cédula de Identidad (CI)", with: "1.123.123-1")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in UYU.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("uruguayan")
        expect(compliance_info.last_name).to eq("creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("montevideo")
        expect(compliance_info.zip_code).to eq("11000")
        expect(compliance_info.phone).to eq("+5989876543")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.routing_number).to eq("999")
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
      end
    end

    describe "Mauritian creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Mauritius"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "mauritian")
        fill_in("Last name", with: "creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "port louis")
        fill_in("Phone number", with: "51234567")
        fill_in("Postal code", with: "11324")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "mauritian creator")
        fill_in("SWIFT / BIC Code", with: "BANKMUMUXYZ")
        fill_in("IBAN", with: "MU17BOMM0101101030300200000MUR")
        fill_in("Confirm IBAN", with: "MU17BOMM0101101030300200000MUR")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in MUR.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("mauritian")
        expect(compliance_info.last_name).to eq("creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("port louis")
        expect(compliance_info.zip_code).to eq("11324")
        expect(compliance_info.phone).to eq("+23051234567")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKMUMUXYZ")
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("MU17BOMM0101101030300200000MUR")
      end
    end

    describe "Ghanaian creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Ghana"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "ghanaian")
        fill_in("Last name", with: "creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Accra")
        fill_in("Phone number", with: "302213850")
        fill_in("Postal code", with: "00233")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "ghanaian creator")
        fill_in("Bank code", with: "022112")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in GHS.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("ghanaian")
        expect(compliance_info.last_name).to eq("creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Accra")
        expect(compliance_info.zip_code).to eq("00233")
        expect(compliance_info.phone).to eq("+233302213850")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.routing_number).to eq("022112")
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
      end

      it "refuses the bank code 123456 before saving" do
        visit settings_payments_path

        fill_in("First name", with: "ghanaian")
        fill_in("Last name", with: "creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Accra")
        fill_in("Phone number", with: "302213850")
        fill_in("Postal code", with: "00233")
        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")
        fill_in("Pay to the order of", with: "ghanaian creator")
        expect(find_field("Bank code")[:placeholder]).to be_blank
        fill_in("Bank code", with: "123456")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        click_on("Update settings")

        expect(page).to have_status(text: "Enter the 6-digit sort code of your own bank branch.")
        expect(@user.reload.active_bank_account).to be_nil
      end

      it "allows saving unrelated changes when a legacy individual P.O. Box address is unchanged" do
        allow_any_instance_of(User).to receive(:can_setup_paypal_payouts?).and_return(true)
        @user.update!(payment_address: "ghanaian@example.com")
        @user.alive_user_compliance_info.dup_and_save! do |new_compliance_info|
          new_compliance_info.first_name = "ghanaian"
          new_compliance_info.last_name = "creator"
          new_compliance_info.street_address = "PO Box 99, Accra"
          new_compliance_info.city = "Accra"
          new_compliance_info.phone = "+233302213850"
          new_compliance_info.zip_code = "00233"
          new_compliance_info.birthday = Date.new(1980, 1, 1)
        end

        visit settings_payments_path

        fill_in("First name", with: "newfirst", fill_options: { clear: :backspace })
        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(@user.reload.alive_user_compliance_info.first_name).to eq("newfirst")
        expect(@user.alive_user_compliance_info.street_address).to eq("PO Box 99, Accra")
      end

      it "allows saving unrelated changes when a hidden legacy business P.O. Box address is unchanged for an individual" do
        allow_any_instance_of(User).to receive(:can_setup_paypal_payouts?).and_return(true)
        @user.update!(payment_address: "ghanaian@example.com")
        @user.alive_user_compliance_info.dup_and_save! do |new_compliance_info|
          new_compliance_info.first_name = "ghanaian"
          new_compliance_info.last_name = "creator"
          new_compliance_info.street_address = "address_full_match"
          new_compliance_info.business_street_address = "PO Box 77, Accra"
          new_compliance_info.city = "Accra"
          new_compliance_info.phone = "+233302213850"
          new_compliance_info.zip_code = "00233"
          new_compliance_info.birthday = Date.new(1980, 1, 1)
        end

        visit settings_payments_path

        fill_in("First name", with: "newfirst", fill_options: { clear: :backspace })
        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(@user.reload.alive_user_compliance_info.first_name).to eq("newfirst")
        expect(@user.alive_user_compliance_info.business_street_address).to eq("PO Box 77, Accra")
      end

      it "does not allow saving an individual P.O. Box address" do
        visit settings_payments_path

        choose "Individual"
        fill_in("Phone number", with: "302213850")

        find_field("Address", match: :first).set("P.O. Box 123, High street")

        expect do
          click_on "Update settings"
          expect(page).to have_status(text: "We require a valid physical address in Ghana. We cannot accept a P.O. Box as a valid address.")
        end.to_not change { @user.alive_user_compliance_info.reload.street_address }
      end

      it "does not allow saving a business P.O. Box address" do
        visit settings_payments_path

        fill_in("First name", with: "ghanaian")
        fill_in("Last name", with: "creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Accra")
        fill_in("Phone number", with: "302213850")
        fill_in("Postal code", with: "00233")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        choose "Business"

        fill_in "Legal business name", with: "Acme"
        select("LLC", from: "Type")
        find_field("Address", match: :first).set("PO Box 123 High street")
        find_field("City", match: :first).set("Accra")
        find_field("Postal code", match: :first).set("00233")
        fill_in "Business phone number", with: "302213850"
        fill_in "Company tax ID", with: "000000000"

        fill_in("Pay to the order of", with: "ghanaian creator")
        fill_in("Bank code", with: "022112")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect do
          click_on "Update settings"
          expect(page).to have_status(text: "We require a valid physical address in Ghana. We cannot accept a P.O. Box as a valid address.")
        end.to_not change { @user.alive_user_compliance_info.reload.business_street_address }
      end
    end

    describe "Jamaican creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Jamaica"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "jamaican")
        fill_in("Last name", with: "creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "kingston")
        fill_in("Phone number", with: "8767654321")
        fill_in("Postal code", with: "JMAAW01")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "jamaican creator")
        fill_in("Bank code", with: "111")
        fill_in("Branch code", with: "00000")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in JMD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank and branch code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("jamaican")
        expect(compliance_info.last_name).to eq("creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("kingston")
        expect(compliance_info.zip_code).to eq("JMAAW01")
        expect(compliance_info.phone).to eq("+18767654321")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.routing_number).to eq("111-00000")
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
      end
    end

    describe "Omani creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Oman"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path
        fill_in("First name", with: "omani")
        fill_in("Last name", with: "creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "muscat")
        fill_in("Phone number", with: "96896896")
        fill_in("Postal code", with: "112")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "omani creator")
        fill_in("SWIFT / BIC", with: "BANKOMOMXXX")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in OMR.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("omani")
        expect(compliance_info.last_name).to eq("creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("muscat")
        expect(compliance_info.zip_code).to eq("112")
        expect(compliance_info.phone).to eq("+96896896896")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKOMOMXXX")
      end
    end

    describe "Tunisia creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Tunisia"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path
        fill_in("First name", with: "tunisian")
        fill_in("Last name", with: "creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Tunis")
        fill_in("Phone number", with: "98765432")
        fill_in("Postal code", with: "1001")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "tunisian creator")
        fill_in("IBAN", with: "TN5904018104004942712345")
        fill_in("Confirm IBAN", with: "TN5904018104004942712345")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in TND.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("tunisian")
        expect(compliance_info.last_name).to eq("creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Tunis")
        expect(compliance_info.zip_code).to eq("1001")
        expect(compliance_info.phone).to eq("+21698765432")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.routing_number).to be nil
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("TN5904018104004942712345")
      end
    end

    describe "Dominican Republic creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Dominican Republic"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Dominican Republic")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Santo Domingo")
        fill_in("Phone number", with: "8091234567")
        fill_in("Postal code", with: "10101")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1901", from: "Year")

        fill_in("Pay to the order of", with: "Dominican Republic Creator")
        fill_in("Bank code", with: "999")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")
        fill_in("Cédula de identidad y electoral (CIE)", with: "123-1234567-1")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in DOP.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank and branch code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Dominican Republic")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Santo Domingo")
        expect(compliance_info.zip_code).to eq("10101")
        expect(compliance_info.phone).to eq("+18091234567")
        expect(compliance_info.birthday).to eq(Date.new(1901, 1, 1))
        expect(@user.reload.active_bank_account.routing_number).to eq("999")
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
      end
    end

    describe "Pakistan creator" do
      let(:cnic_label) { "National Identity Card Number (SNIC or CNIC)" }
      let(:padded_pastes) { ["12345-1234567-1", " 12345-1234567-1", "12345-1234567-1\u00a0", "\u00a012345-1234567-1 "] }

      def paste_each_into(field)
        padded_pastes.each do |pasted|
          field.set("")
          field.click
          page.execute_script("document.execCommand('insertText', false, arguments[0])", pasted)
          expect(field.value).to eq(pasted)
        end
      end

      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Pakistan"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "saves a CNIC typed with the dashes printed on the card" do
        visit settings_payments_path

        fill_in("First name", with: "Pakistan")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Lahore")
        fill_in("Phone number", with: "3001234567")
        fill_in("Postal code", with: "54000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")
        select("Pakistan", from: "Nationality")

        fill_in("Pay to the order of", with: "Pakistan Creator")
        fill_in("SWIFT / BIC Code", with: "BANKPKKAXXX")
        fill_in("IBAN", with: "PK36SCBL0000001123456702")
        fill_in("Confirm IBAN", with: "PK36SCBL0000001123456702")
        fill_in(cnic_label, with: "12345-1234567-1")

        expect(page).to have_field(cnic_label, with: "12345-1234567-1")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(@user.alive_user_compliance_info.individual_tax_id).to eq("1234512345671")
        expect(Stripe::Account).to have_received(:create)
          .with(hash_including(country: "PK", individual: hash_including(id_number: "1234512345671")), anything)
      end

      it "keeps a pasted CNIC whole, spaces included, and rejects a malformed one" do
        visit settings_payments_path

        cnic = find_field(cnic_label)
        paste_each_into(cnic)

        cnic.set("P1234512345671")
        click_on("Update settings")

        expect(page).to have_status(text: "Your CNIC must be 13 digits")
        expect(cnic["aria-invalid"]).to eq("true")
      end

      it "keeps a CNIC pasted into the beneficial owner form whole" do
        @user.alive_user_compliance_info.mark_deleted!
        create(:user_compliance_info_business, user: @user, business_country: "Pakistan", country: "Pakistan")
        create(:merchant_account, user: @user)
        allow(Stripe::Account).to receive(:list_persons).and_return({ "data" => [] })

        visit settings_payments_path
        click_on("Add beneficial owner")

        within("[role=dialog]") { paste_each_into(find_field(cnic_label)) }
      end
    end

    describe "Uzbekistan creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Uzbekistan"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Uzbekistan")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Tashkent")
        fill_in("Phone number", with: "987654321")
        fill_in("Postal code", with: "100000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1901", from: "Year")

        fill_in("Pay to the order of", with: "Uzbekistan Creator")
        fill_in("SWIFT/BIC code", with: "AAAAUZUZXXX")
        fill_in("MFO (branch code)", with: "00000")
        fill_in("Account #", with: "99934500012345670024")
        fill_in("Confirm account #", with: "99934500012345670024")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in UZS.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank and branch code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Uzbekistan")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Tashkent")
        expect(compliance_info.zip_code).to eq("100000")
        expect(compliance_info.phone).to eq("+998987654321")
        expect(compliance_info.birthday).to eq(Date.new(1901, 1, 1))
        expect(@user.reload.active_bank_account.routing_number).to eq("AAAAUZUZXXX-00000")
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("99934500012345670024")
      end
    end

    describe "Bolivia creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Bolivia"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Bolivian")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "La Paz")
        fill_in("Phone number", with: "21234567")
        fill_in("Postal code", with: "0000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1901", from: "Year")

        fill_in("Pay to the order of", with: "Chuck Bartowski")
        select("Cooperativa San Joaquín", from: "Bank")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")
        fill_in("Cédula de Identidad (CI)", with: "00123456")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in BOB.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_field("Bank", with: "Cooperativa San Joaquín", disabled: true)
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Bolivian")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("La Paz")
        expect(compliance_info.zip_code).to eq("0000")
        expect(compliance_info.phone).to eq("+59121234567")
        expect(compliance_info.birthday).to eq(Date.new(1901, 1, 1))
        expect(@user.reload.active_bank_account.routing_number).to eq("040")
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
      end
    end

    describe "Gabon creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Gabon"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Gabonese")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Libreville")
        fill_in("Phone number", with: "6123456")
        fill_in("Postal code", with: "00241")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Gabonese Creator")
        fill_in("SWIFT / BIC Code", with: "BANKGAGAXXX")
        fill_in("Account #", with: "00001234567890123456789")
        fill_in("Confirm account #", with: "00001234567890123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in XAF.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Gabonese")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Libreville")
        expect(compliance_info.zip_code).to eq("00241")
        expect(compliance_info.phone).to eq("+2416123456")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("00001234567890123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKGAGAXXX")
      end
    end

    describe "Gambia creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Gambia"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Gambian")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Banjul")
        fill_in("Phone number", with: "3123456")

        # Gambia has no postal codes in its official addressing format, so the field is not shown
        # and saving without one has to work.
        expect(page).to have_no_field("Postal code")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Gambian Creator")
        fill_in("SWIFT / BIC Code", with: "AAAAGMGMXYZ")
        fill_in("Account #", with: "000123000456000789")
        fill_in("Confirm account #", with: "000123000456000789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in GMD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Gambian")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Banjul")
        expect(compliance_info.zip_code).to be_blank
        expect(compliance_info.phone).to eq("+2203123456")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123000456000789")
        expect(@user.reload.active_bank_account.routing_number).to eq("AAAAGMGMXYZ")
      end
    end

    describe "Monaco creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Monaco"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Monaco")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Monaco")
        fill_in("Phone number", with: "612345678")
        fill_in("Postal code", with: "98000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Monaco Creator")
        fill_in("IBAN", with: "MC5810096180790123456789085")
        fill_in("Confirm IBAN", with: "MC5810096180790123456789085")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in EUR.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Monaco")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Monaco")
        expect(compliance_info.zip_code).to eq("98000")
        expect(compliance_info.phone).to eq("+377612345678")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("MC5810096180790123456789085")
        expect(@user.reload.active_bank_account.routing_number).to be nil
      end
    end

    describe "Moldovan creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Moldova"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Moldova")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Chisinau")
        fill_in("Phone number", with: "71234567")
        fill_in("Postal code", with: "2001")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1901", from: "Year")

        fill_in("Pay to the order of", with: "Moldova Creator")
        fill_in("SWIFT / BIC Code", with: "BANKMDMDXXX")
        fill_in("IBAN", with: "MD07AG123456789012345678")
        fill_in("Confirm IBAN", with: "MD07AG123456789012345678")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in MDL.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Moldova")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Chisinau")
        expect(compliance_info.zip_code).to eq("2001")
        expect(compliance_info.phone).to eq("+37371234567")
        expect(compliance_info.birthday).to eq(Date.new(1901, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("MD07AG123456789012345678")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKMDMDXXX")
      end
    end

    describe "North Macedonia creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "North Macedonia"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "North Macedonian")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "skopje")
        fill_in("Phone number", with: "23456789")
        fill_in("Postal code", with: "1000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "barnabas ngagy")
        fill_in("IBAN", with: "MK49250120000058907")
        fill_in("Confirm IBAN", with: "MK49250120000058907")
        fill_in("SWIFT / BIC Code", with: "BANKMK2XXXX")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in MKD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("North Macedonian")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("skopje")
        expect(compliance_info.zip_code).to eq("1000")
        expect(compliance_info.phone).to eq("+38923456789")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("MK49250120000058907")
        expect(@user.active_bank_account.routing_number).to eq("BANKMK2XXXX")
      end
    end

    describe "Ethiopia creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Ethiopia"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Ethiopia")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "eth")
        fill_in("Phone number", with: "912345678")
        fill_in("Postal code", with: "1100")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1901", from: "Year")

        fill_in("Pay to the order of", with: "Ethiopia Creator")
        fill_in("SWIFT / BIC Code", with: "BANKETETXXX")
        fill_in("Account #", with: "0000000012345")
        fill_in("Confirm account #", with: "0000000012345")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in ETB.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Ethiopia")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("eth")
        expect(compliance_info.zip_code).to eq("1100")
        expect(compliance_info.phone).to eq("+251912345678")
        expect(compliance_info.birthday).to eq(Date.new(1901, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("0000000012345")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKETETXXX")
      end
    end

    describe "Brunei creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Brunei"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Brunei")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "brun")
        fill_in("Phone number", with: "2294567")
        fill_in("Postal code", with: "1100")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1901", from: "Year")

        fill_in("Pay to the order of", with: "Brunei Creator")
        fill_in("SWIFT / BIC Code", with: "BANKBNBBXXX")
        fill_in("Account #", with: "0000123456789")
        fill_in("Confirm account #", with: "0000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in BND.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Brunei")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("brun")
        expect(compliance_info.zip_code).to eq("1100")
        expect(compliance_info.phone).to eq("+6732294567")
        expect(compliance_info.birthday).to eq(Date.new(1901, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("0000123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKBNBBXXX")
      end
    end

    describe "Guyana creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Guyana"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Guyana")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "guy")
        fill_in("Phone number", with: "6291234")
        fill_in("Postal code", with: "1100")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1901", from: "Year")

        fill_in("Pay to the order of", with: "Guyana Creator")
        fill_in("SWIFT / BIC Code", with: "AAAAGYGGXYZ")
        fill_in("Branch code", with: "12345678")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in GYD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT/BIC and branch code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Guyana")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("guy")
        expect(compliance_info.zip_code).to eq("1100")
        expect(compliance_info.phone).to eq("+5926291234")
        expect(compliance_info.birthday).to eq(Date.new(1901, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("AAAAGYGGXYZ-12345678")
      end
    end

    describe "Guatemala creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Guatemala"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Guatemala")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "guatemala")
        fill_in("Phone number", with: "31234567")
        fill_in("Postal code", with: "1100")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1901", from: "Year")

        fill_in("Pay to the order of", with: "Guatemala Creator")
        fill_in("SWIFT / BIC Code", with: "BANKGTGCXYZ")
        fill_in("IBAN", with: "GT82TRAJ01020000001210029690")
        fill_in("Confirm IBAN", with: "GT82TRAJ01020000001210029690")

        fill_in("Número de Identificación Tributaria (NIT)", with: "1234567-8")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in GTQ.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Guatemala")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("guatemala")
        expect(compliance_info.zip_code).to eq("1100")
        expect(compliance_info.phone).to eq("+50231234567")
        expect(compliance_info.birthday).to eq(Date.new(1901, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("GT82TRAJ01020000001210029690")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKGTGCXYZ")
      end
    end

    describe "Panamanian creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Panama"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Panamanian")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Panama City")
        fill_in("Phone number", with: "61234567")
        fill_in("Postal code", with: "00000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1901", from: "Year")

        fill_in("Pay to the order of", with: "Panamanian creator")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")
        fill_in("SWIFT / BIC Code", with: "BANKPAPAXXX")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in USD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Panamanian")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Panama City")
        expect(compliance_info.zip_code).to eq("00000")
        expect(compliance_info.phone).to eq("+50761234567")
        expect(compliance_info.birthday).to eq(Date.new(1901, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKPAPAXXX")
      end

      it "allows to enter the 8-character SWIFT / BIC code a Panamanian bank publishes" do
        visit settings_payments_path

        fill_in("First name", with: "Panamanian")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Panama City")
        fill_in("Phone number", with: "61234567")
        fill_in("Postal code", with: "00000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1901", from: "Year")

        fill_in("Pay to the order of", with: "Panamanian creator")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")
        fill_in("SWIFT / BIC Code", with: "BAGEPAPA")

        expect(page).to have_content("Your bank's SWIFT/BIC code, 8 or 11 characters")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(@user.reload.active_bank_account.routing_number).to eq("BAGEPAPA")
      end
    end

    describe "Bangladesh creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Bangladesh"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Bangladesh")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "dhaka")
        fill_in("Phone number", with: "1312345678")
        fill_in("Postal code", with: "1100")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Personal ID number", with: "000000000")
        select("Bangladesh", from: "Nationality")

        fill_in("Pay to the order of", with: "Bangladesh Creator")
        fill_in("Bank code", with: "110000000")
        fill_in("Account #", with: "0000123456789")
        fill_in("Confirm account #", with: "0000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in BDT.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Bangladesh")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("dhaka")
        expect(compliance_info.zip_code).to eq("1100")
        expect(compliance_info.phone).to eq("+8801312345678")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(compliance_info.individual_tax_id).to eq("000000000")
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("0000123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("110000000")
      end
    end

    describe "Bhutan creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Bhutan"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Bhutan")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "bhutan")
        fill_in("Phone number", with: "12345678")
        fill_in("Postal code", with: "43200")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Bhutan Creator")
        fill_in("SWIFT / BIC Code", with: "BANKBTBTXXX")
        fill_in("Account #", with: "0000123456789")
        fill_in("Confirm account #", with: "0000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in BTN.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Bhutan")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("bhutan")
        expect(compliance_info.zip_code).to eq("43200")
        expect(compliance_info.phone).to eq("+97512345678")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("0000123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKBTBTXXX")
      end
    end

    describe "Laos creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Lao People's Democratic Republic"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Laos")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "laos")
        fill_in("Phone number", with: "21123456")
        fill_in("Postal code", with: "43200")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Laos Creator")
        fill_in("SWIFT / BIC Code", with: "BANKLALAXXX")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in LAK.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Laos")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("laos")
        expect(compliance_info.zip_code).to eq("43200")
        expect(compliance_info.phone).to eq("+85621123456")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(compliance_info.country).to eq("Lao People's Democratic Republic")
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKLALAXXX")
      end
    end

    describe "Mozambique creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Mozambique"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Mozambique")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "mz")
        fill_in("Phone number", with: "811234567")
        fill_in("Postal code", with: "43200")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Mozambique Taxpayer Single ID Number (NUIT)", with: "000000000")

        fill_in("Pay to the order of", with: "Mozambique Creator")
        fill_in("SWIFT / BIC Code", with: "BANKMZMXXXX")
        fill_in("Account #", with: "001234567890123456789")
        fill_in("Confirm account #", with: "001234567890123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in MZN.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Mozambique")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("mz")
        expect(compliance_info.zip_code).to eq("43200")
        expect(compliance_info.phone).to eq("+258811234567")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(compliance_info.individual_tax_id).to eq("000000000")
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("001234567890123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKMZMXXXX")
      end

      # The account-number inputs carry a per-country `pattern`, but this page saves through Inertia
      # rather than submitting the form, so the browser never enforces it — Show.tsx runs the same
      # check itself. This is the only test that covers that wiring: delete the call and the field
      # goes back to hinting a format nothing checks, which is the bug this all exists to fix.
      it "refuses to save an account number its bank-account model would reject" do
        visit settings_payments_path

        fill_in("First name", with: "Mozambique")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "mz")
        fill_in("Phone number", with: "811234567")
        fill_in("Postal code", with: "43200")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Mozambique Taxpayer Single ID Number (NUIT)", with: "000000000")

        fill_in("Pay to the order of", with: "Mozambique Creator")
        fill_in("SWIFT / BIC Code", with: "BANKMZMXXXX")
        # The generic example the form used to show every non-IBAN country. MozambiqueBankAccount
        # requires exactly 21 characters, so this can never save.
        fill_in("Account #", with: "1234567890")
        fill_in("Confirm account #", with: "1234567890")

        click_on("Update settings")

        expect(page).to have_status(text: "Enter your 21-character NIB, without the MZ IBAN prefix")
        expect(@user.reload.active_bank_account).to be_nil
      end
    end

    describe "El Salvadoran creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "El Salvador"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "El Salvadorian")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "San Salvador")
        fill_in("Phone number", with: "68765432")
        fill_in("Postal code", with: "1101")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1901", from: "Year")

        fill_in("Pay to the order of", with: "El Salvadorian Creator")
        fill_in("Account number", with: "12345678901234")
        fill_in("Confirm account number", with: "12345678901234")
        fill_in("SWIFT / BIC Code", with: "BANKSVS1XXX")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in USD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("El Salvadorian")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("San Salvador")
        expect(compliance_info.zip_code).to eq("1101")
        expect(compliance_info.phone).to eq("+50368765432")
        expect(compliance_info.birthday).to eq(Date.new(1901, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("12345678901234")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKSVS1XXX")
      end
    end

    describe "Paraguayan creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Paraguay"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Paraguayan")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Asunción")
        fill_in("Phone number", with: "68765432")
        fill_in("Postal code", with: "001001")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1901", from: "Year")

        fill_in("Pay to the order of", with: "Paraguayan Creator")
        fill_in("Bank code", with: "0")
        fill_in("Account #", with: "0567890123456789")
        fill_in("Confirm account #", with: "0567890123456789")
        fill_in("Cédula de Identidad (CI)", with: "1234567")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in PYG.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Paraguayan")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Asunción")
        expect(compliance_info.zip_code).to eq("001001")
        expect(compliance_info.phone).to eq("+59568765432")
        expect(compliance_info.birthday).to eq(Date.new(1901, 1, 1))
        expect(@user.reload.active_bank_account.routing_number).to eq("0")
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("0567890123456789")
      end
    end

    describe "Armenian creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Armenia"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Armenian")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Yerevan")
        fill_in("Phone number", with: "77123456")
        fill_in("Postal code", with: "0010")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Armenian Creator")
        fill_in("SWIFT / BIC Code", with: "BANKAMNNXXX")
        fill_in("Account #", with: "00001234567")
        fill_in("Confirm account #", with: "00001234567")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in AMD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Armenian")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Yerevan")
        expect(compliance_info.zip_code).to eq("0010")
        expect(compliance_info.phone).to eq("+37477123456")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("00001234567")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKAMNNXXX")
      end
    end

    describe "Madagascar creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Madagascar"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "malagasy")
        fill_in("Last name", with: "creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Antananarivo")
        fill_in("Phone number", with: "321234567")
        fill_in("Postal code", with: "101")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "malagasy creator")
        fill_in("SWIFT / BIC Code", with: "BANKMGMGXXX")
        fill_in("IBAN", with: "MG4800005000011234567890123")
        fill_in("Confirm IBAN", with: "MG4800005000011234567890123")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in MGA.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("malagasy")
        expect(compliance_info.last_name).to eq("creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Antananarivo")
        expect(compliance_info.zip_code).to eq("101")
        expect(compliance_info.phone).to eq("+261321234567")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("MG4800005000011234567890123")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKMGMGXXX")
      end
    end

    describe "Sri Lankan creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Sri Lanka"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Sri Lankan")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Colombo")
        fill_in("Phone number", with: "712345678")
        fill_in("Postal code", with: "00100")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Sri Lankan Creator")
        fill_in("Bank code", with: "AAAALKLXXXX")
        fill_in("Branch code", with: "7010999")
        fill_in("Account #", with: "0000012345")
        fill_in("Confirm account #", with: "0000012345")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in LKR.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("Bank and branch code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Sri Lankan")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Colombo")
        expect(compliance_info.zip_code).to eq("00100")
        expect(compliance_info.phone).to eq("+94712345678")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("0000012345")
        expect(@user.reload.active_bank_account.routing_number).to eq("AAAALKLXXXX-7010999")
      end
    end

    describe "Kuwaiti creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Kuwait"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Kuwaiti")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Kuwait City")
        fill_in("Phone number", with: "50123456")
        fill_in("Postal code", with: "12345")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Kuwaiti Creator")
        fill_in("SWIFT / BIC Code", with: "BANKKWKWXYZ")
        fill_in("IBAN", with: "KW81CBKU0000000000001234560101")
        fill_in("Confirm IBAN", with: "KW81CBKU0000000000001234560101")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in KWD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Kuwaiti")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Kuwait City")
        expect(compliance_info.zip_code).to eq("12345")
        expect(compliance_info.phone).to eq("+96550123456")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("KW81CBKU0000000000001234560101")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKKWKWXYZ")
      end
    end

    describe "Icelandic creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Iceland"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Icelandic")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Reykjavík")
        fill_in("Phone number", with: "6123456")
        fill_in("Postal code", with: "101")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Icelandic Creator")
        fill_in("IBAN", with: "IS140159260076545510730339")
        fill_in("Confirm IBAN", with: "IS140159260076545510730339")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in EUR.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Icelandic")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Reykjavík")
        expect(compliance_info.zip_code).to eq("101")
        expect(compliance_info.phone).to eq("+3546123456")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("IS140159260076545510730339")
      end
    end

    describe "Qatar creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Qatar"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Qatar")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Doha")
        fill_in("Phone number", with: "33123456")
        fill_in("Postal code", with: "12345")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Qatar Creator")
        fill_in("SWIFT / BIC Code", with: "AAAAQAQAXXX")
        fill_in("IBAN", with: "QA87CITI123456789012345678901")
        fill_in("Confirm IBAN", with: "QA87CITI123456789012345678901")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in QAR.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Qatar")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Doha")
        expect(compliance_info.zip_code).to eq("12345")
        expect(compliance_info.phone).to eq("+97433123456")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("QA87CITI123456789012345678901")
        expect(@user.reload.active_bank_account.routing_number).to eq("AAAAQAQAXXX")
      end

      it "accepts the 8-character SWIFT / BIC code a Qatari bank publishes" do
        visit settings_payments_path

        fill_in("First name", with: "Qatar")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Doha")
        fill_in("Phone number", with: "33123456")
        fill_in("Postal code", with: "12345")
        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")
        fill_in("Pay to the order of", with: "Qatar Creator")
        fill_in("SWIFT / BIC Code", with: "QNBAQAQA")
        fill_in("IBAN", with: "QA87CITI123456789012345678901")
        fill_in("Confirm IBAN", with: "QA87CITI123456789012345678901")

        expect(page).to have_content("Your bank's SWIFT/BIC code, 8 or 11 characters")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(@user.reload.active_bank_account.routing_number).to eq("QNBAQAQA")
      end
    end

    describe "Bahamas creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Bahamas"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Bahamas")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Nassau")
        fill_in("Phone number", with: "2421234567")
        fill_in("Postal code", with: "12345")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Bahamas Creator")
        fill_in("SWIFT / BIC Code", with: "BANKBSNSXXX")
        fill_in("Account #", with: "0001234")
        fill_in("Confirm account #", with: "0001234")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in BSD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Bahamas")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Nassau")
        expect(compliance_info.zip_code).to eq("12345")
        expect(compliance_info.phone).to eq("+12421234567")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("0001234")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKBSNSXXX")
      end
    end

    describe "Saint Lucia creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Saint Lucia"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Saint Lucia")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Castries")
        fill_in("Phone number", with: "7581234567")
        fill_in("Postal code", with: "12345")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Saint Lucia Creator")
        fill_in("SWIFT / BIC Code", with: "BANKLCLCXYZ")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in XCD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Saint Lucia")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Castries")
        expect(compliance_info.zip_code).to eq("12345")
        expect(compliance_info.phone).to eq("+17581234567")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKLCLCXYZ")
      end
    end

    describe "Senegal creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Senegal"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Senegal")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Dakar")
        fill_in("Phone number", with: "338215322")
        fill_in("Postal code", with: "12500")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Senegal Creator")
        fill_in("IBAN", with: "SN08SN0100152000048500003035")
        fill_in("Confirm IBAN", with: "SN08SN0100152000048500003035")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in XOF.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Senegal")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Dakar")
        expect(compliance_info.zip_code).to eq("12500")
        expect(compliance_info.phone).to eq("+221338215322")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("SN08SN0100152000048500003035")
      end
    end

    describe "Angola creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Angola"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Angola")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "angola")
        fill_in("Phone number", with: "923123456")
        fill_in("Postal code", with: "43200")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Angola Creator")
        fill_in("SWIFT / BIC Code", with: "BANKAOAOXXX")
        fill_in("IBAN", with: "AO06004400006729503010102")
        fill_in("Confirm IBAN", with: "AO06004400006729503010102")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in AOA.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Angola")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("angola")
        expect(compliance_info.zip_code).to eq("43200")
        expect(compliance_info.phone).to eq("+244923123456")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("AO06004400006729503010102")
        expect(@user.reload.active_bank_account.send(:routing_number)).to eq("BANKAOAOXXX")
      end
    end

    describe "Niger creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Niger"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Niger")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "niger")
        fill_in("Phone number", with: "70312345")
        fill_in("Postal code", with: "43200")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Niger Creator")
        fill_in("IBAN", with: "NE58NE0380100100130305000268")
        fill_in("Confirm IBAN", with: "NE58NE0380100100130305000268")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in XOF.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Niger")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("niger")
        expect(compliance_info.zip_code).to eq("43200")
        expect(compliance_info.phone).to eq("+22770312345")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("NE58NE0380100100130305000268")
        expect(@user.reload.active_bank_account.routing_number).to be nil
      end
    end

    describe "San Marino creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "San Marino"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "San Marino")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "sm")
        fill_in("Phone number", with: "62312345")
        fill_in("Postal code", with: "43200")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "San Marino Creator")
        fill_in("SWIFT / BIC Code", with: "AAAASMSMXXX")
        fill_in("IBAN", with: "SM86U0322509800000000270100")
        fill_in("Confirm IBAN", with: "SM86U0322509800000000270100")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in EUR.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("San Marino")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("sm")
        expect(compliance_info.zip_code).to eq("43200")
        expect(compliance_info.phone).to eq("+37862312345")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("SM86U0322509800000000270100")
        expect(@user.reload.active_bank_account.send(:routing_number)).to eq("AAAASMSMXXX")
      end
    end

    describe "Cambodia creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Cambodia"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Cambodia")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Phnom Penh")
        fill_in("Phone number", with: "124980335")
        fill_in("Postal code", with: "12000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Cambodia Creator")
        fill_in("Account #", with: "000123456789")
        fill_in("Confirm account #", with: "000123456789")
        fill_in("SWIFT / BIC Code", with: "AAAAKHKHXXX")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in KHR.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Cambodia")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Phnom Penh")
        expect(compliance_info.zip_code).to eq("12000")
        expect(compliance_info.phone).to eq("+855124980335")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("000123456789")
        expect(@user.reload.active_bank_account.routing_number).to eq("AAAAKHKHXXX")
      end
    end

    describe "Mongolia creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Mongolia"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Mongolia")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Ulaanbaatar")
        fill_in("Phone number", with: "124980335")
        fill_in("Postal code", with: "14200")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Mongolia Creator")
        fill_in("Account #", with: "0002222001")
        fill_in("Confirm account #", with: "0002222001")
        fill_in("SWIFT / BIC Code", with: "BANKMNUBXXX")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in MNT.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Mongolia")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Ulaanbaatar")
        expect(compliance_info.zip_code).to eq("14200")
        expect(compliance_info.phone).to eq("+976124980335")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("0002222001")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKMNUBXXX")
      end
    end

    describe "Algeria creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Algeria"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Algeria")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Algiers")
        fill_in("Phone number", with: "555123456")
        fill_in("Postal code", with: "16000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Algeria Creator")
        fill_in("Account #", with: "00001234567890123456")
        fill_in("Confirm account #", with: "00001234567890123456")
        fill_in("SWIFT / BIC Code", with: "EPALDZAL")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in DZD.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Algeria")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Algiers")
        expect(compliance_info.zip_code).to eq("16000")
        expect(compliance_info.phone).to eq("+213555123456")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("00001234567890123456")
        expect(@user.reload.active_bank_account.routing_number).to eq("EPALDZAL")
      end

      it "refuses the form's old example SWIFT / BIC code" do
        visit settings_payments_path

        fill_in("First name", with: "Algeria")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Algiers")
        fill_in("Phone number", with: "555123456")
        fill_in("Postal code", with: "16000")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Algeria Creator")
        fill_in("Account #", with: "00001234567890123456")
        fill_in("Confirm account #", with: "00001234567890123456")
        fill_in("SWIFT / BIC Code", with: "AAAADZDZXXX")

        click_on("Update settings")

        expect(page).to have_status(text: "That is the form's example, not a real code. Enter your own bank's SWIFT / BIC code.")
        expect(@user.reload.active_bank_account).to be_nil
      end
    end

    describe "Macao creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Macao"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Macao")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Macao")
        fill_in("Phone number", with: "66123456")
        fill_in("Postal code", with: "999078")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Macao Creator")
        fill_in("Account #", with: "0000000001234567897")
        fill_in("Confirm account #", with: "0000000001234567897")
        fill_in("SWIFT / BIC Code", with: "BANKMOMXXXX")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in MOP.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).to have_content("SWIFT / BIC code")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Macao")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Macao")
        expect(compliance_info.zip_code).to eq("999078")
        expect(compliance_info.phone).to eq("+85366123456")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("0000000001234567897")
        expect(@user.reload.active_bank_account.routing_number).to eq("BANKMOMXXXX")
      end
    end

    describe "Benin creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Benin"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Benin")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Cotonou")
        fill_in("Phone number", with: "90123456")
        fill_in("Postal code", with: "300271")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Benin Creator")
        fill_in("IBAN", with: "BJ66BJ0610100100144390000769")
        fill_in("Confirm IBAN", with: "BJ66BJ0610100100144390000769")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in XOF.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Benin")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Cotonou")
        expect(compliance_info.zip_code).to eq("300271")
        expect(compliance_info.phone).to eq("+22990123456")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("BJ66BJ0610100100144390000769")
      end
    end

    describe "Cote d'Ivoire creator" do
      before do
        old_user_compliance_info = @user.alive_user_compliance_info
        new_user_compliance_info = old_user_compliance_info.dup
        new_user_compliance_info.country = "Cote d'Ivoire"
        ActiveRecord::Base.transaction do
          old_user_compliance_info.mark_deleted!
          new_user_compliance_info.save!
        end
      end

      it "allows to enter bank account details" do
        visit settings_payments_path

        fill_in("First name", with: "Cote d'Ivoire")
        fill_in("Last name", with: "Creator")
        fill_in("Address", with: "address_full_match")
        fill_in("City", with: "Abidjan")
        fill_in("Phone number", with: "+2252512345678")
        fill_in("Postal code", with: "1100")

        select("1", from: "Day")
        select("January", from: "Month")
        select("1980", from: "Year")

        fill_in("Pay to the order of", with: "Cote d'Ivoire Creator")
        fill_in("IBAN", with: "CI93CI0080111301134291200589")
        fill_in("Confirm IBAN", with: "CI93CI0080111301134291200589")

        expect(page).to have_content("Must exactly match the name on your bank account")
        expect(page).to have_content("Payouts will be made in XOF.")

        click_on("Update settings")

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(page).not_to have_content("Routing number")
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq("Cote d'Ivoire")
        expect(compliance_info.last_name).to eq("Creator")
        expect(compliance_info.street_address).to eq("address_full_match")
        expect(compliance_info.city).to eq("Abidjan")
        expect(compliance_info.zip_code).to eq("1100")
        expect(compliance_info.phone).to eq("+2252512345678")
        expect(compliance_info.birthday).to eq(Date.new(1980, 1, 1))
        expect(@user.reload.active_bank_account.send(:account_number_decrypted)).to eq("CI93CI0080111301134291200589")
      end
    end

    context "when there is no compliance info" do
      before do
        @user.alive_user_compliance_info.mark_deleted!
      end

      it "requires selecting a country before proceeding" do
        visit settings_payments_path
        within_modal do
          expect(page).to have_content "Where are you located?"
          expect(page).to have_button "Save", disabled: true
          expect(find(:select, "Country")).not_to have_selector(:option, "Cuba")
          expect(find(:select, "Country")).not_to have_selector(:option, "Syrian Arab Republic")
          select "United States", from: "Country"
          check "I can provide a valid, government-issued photo ID when my payouts are due"
          expect(page).to have_button "Save", disabled: true
          check "I can provide proof of residence in the country above, or my business is registered there"
          expect(page).to have_button "Save", disabled: false
          click_on "Save"
          wait_for_ajax
        end
        expect(page).to have_selector "h1", text: "Settings"
        expect(page).to_not have_content "We need this information so we can start paying you."

        @user.reload
        compliance_info = @user.alive_user_compliance_info
        expect(compliance_info.country).to eq("United States")
      end
    end

    context "with switching account to user as admin for seller" do
      let(:seller) { @user }

      include_context "with switching account to user as admin for seller"

      it "keeps the form enabled for team admins" do
        visit settings_payments_path
        expect(page).to have_field("First name", disabled: false)
        expect(page).to have_button("Update settings")
      end
    end
  end

  describe "Country selection modal" do
    before do
      @user = create(:named_user, payment_address: nil)
      login_as @user
    end

    it "navigates back to previous page when modal is closed" do
      visit settings_main_path
      find('a[role="tab"]', text: "Payments").click
      expect(page).to have_content("Where are you located?")
      find("button[aria-label='Close']").click
      expect(page).to have_current_path(settings_main_path)
    end

    it "navigates to dashboard page when modal is closed and no previous page exists" do
      visit settings_payments_path
      expect(page).to have_content("Where are you located?")
      find("button[aria-label='Close']").click
      expect(page).to have_current_path(dashboard_path)
    end

    it "opens fully on screen on a phone whose browser has no CSS translate property", :mobile_view do
      visit settings_payments_path
      expect(page).to have_content("Where are you located?")
      # Chrome before 104 drops the declaration, so this is what those phones render.
      page.execute_script(<<~JS)
        const style = document.createElement("style");
        style.textContent = "* { translate: none !important; }";
        document.head.append(style);
      JS

      dialog, viewport = page.evaluate_script(<<~JS)
        [document.querySelector("[role=dialog]").getBoundingClientRect().toJSON(), { width: window.innerWidth, height: window.innerHeight }]
      JS
      expect(dialog["left"]).to be >= 0
      expect(dialog["top"]).to be >= 0
      expect(dialog["right"]).to be <= viewport["width"]
      expect(dialog["bottom"]).to be <= viewport["height"]
    end
  end

  describe "Taxes collection section" do
    before do
      @creator = create(:user_with_compliance_info, name: "Chuck Bartowski", au_backtax_sales_cents: 30000_00, au_backtax_owed_cents: 2727_27)
      create(:user_compliance_info, user: @creator, country: "United States")

      login_as @creator
    end

    it "does not display the backtaxes collection section if creator has not received an email" do
      visit settings_payments_path

      expect(page).not_to have_text("Backtaxes collection")
    end

    describe "when the creator has received an email" do
      before do
        create(:australia_backtax_email_info, user: @creator)
      end

      it "displays the taxes collection section and allows the creator to opt in" do
        visit settings_payments_path

        expect(page).to have_text("Backtaxes collection")

        click_on "Opt-in to backtaxes collection"
        fill_in "Type your full name to opt-in", with: "Chuck Bartowski"
        click_on "Save and opt-in"

        expect(page).to have_text("You've opted in to backtaxes collection.")
        expect(@creator.backtax_agreements.count).to eq(1)
        expect(@creator.backtax_agreements.first.signature).to eq("Chuck Bartowski")
      end

      it "renders an error message when the creator provides an invalid name for a signature" do
        visit settings_payments_path

        expect(page).to have_text("Backtaxes collection")

        click_on "Opt-in to backtaxes collection"
        fill_in "Type your full name to opt-in", with: "Chuck"
        click_on "Save and opt-in"

        expect(page).to have_text("Please enter your exact name.")
        expect(@creator.backtax_agreements.count).to eq(0)
      end

      it "allows the creator to open the opt-in modal even if their legal entity name is missing" do
        @creator.fetch_or_build_user_compliance_info
        allow_any_instance_of(UserComplianceInfo).to receive(:legal_entity_name).and_return(nil)

        visit settings_payments_path

        click_on "Opt-in to backtaxes collection"

        expect(page).to have_field("Type your full name to opt-in")
      end
    end
  end

  describe "saved credit cards" do
    before do
      @user = create(:named_user, credit_card: create(:credit_card))
      user_compliance_info = @user.fetch_or_build_user_compliance_info
      user_compliance_info.country = "United States"
      user_compliance_info.save!
      login_as @user
    end

    it "allows user to remove them" do
      visit settings_payments_path
      within_section "Saved credit card", section_element: :section do
        click_on "Remove credit card"
      end
      expect(page).to_not have_section "Saved credit card"
      expect(@user.reload.credit_card_id).to be(nil)
    end

    it "does not allow removing credit cards if requires_credit_card? is true" do
      allow_any_instance_of(User).to receive(:requires_credit_card?).and_return(true)
      visit settings_payments_path
      within_section "Saved credit card", section_element: :section do
        button = find_button("Remove credit card", disabled: true)
        button.hover
        expect(button).to have_tooltip(text: "Please cancel any active preorder or membership purchases before removing your credit card.")
      end
    end
  end

  describe "payout scheduling" do
    let(:user) { create(:named_user) }

    before do
      user_compliance_info = user.fetch_or_build_user_compliance_info
      user_compliance_info.first_name = "John"
      user_compliance_info.last_name = "Smith"
      user_compliance_info.street_address = "123 Main St"
      user_compliance_info.city = "San Francisco"
      user_compliance_info.state = "CA"
      user_compliance_info.zip_code = "94105"
      user_compliance_info.birthday = 20.years.ago.to_date
      user_compliance_info.individual_tax_id = "123456789"
      user_compliance_info.phone = "+12025550123"
      user_compliance_info.country = "United States"
      user_compliance_info.save!
      create(:ach_account_stripe_succeed, user:)
      login_as user
    end

    describe "payouts paused notice" do
      it "shows the warning notice when payouts are paused internally by admin" do
        user.update!(payouts_paused_internally: true)
        visit settings_payments_path

        expect(page).to have_status(text: "Your payouts have been paused by Gumroad.")
      end

      it "does not expose the admin pause reason in the warning notice" do
        user.update!(payouts_paused_internally: true, payouts_paused_by: User.last.id)
        user.comments.create!(
          author_id: User.last.id,
          content: "Chargeback rate is too high.",
          comment_type: Comment::COMMENT_TYPE_PAYOUTS_PAUSED
        )

        visit settings_payments_path

        expect(page).to have_status(text: "Your payouts have been paused by Gumroad.")
        expect(page).not_to have_text("Chargeback rate is too high")
      end

      it "shows the warning notice when payouts are paused internally by Stripe" do
        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)
        visit settings_payments_path

        expect(page).to have_status(text: "Your payouts have been paused by Stripe.")
      end

      it "shows the warning notice when payouts are paused internally by the system" do
        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        visit settings_payments_path

        expect(page).to have_status(text: "Your payouts have been paused for a security review.")
      end

      it "shows the reserve notice instead when the chargeback-rate reserve is active" do
        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        user.comments.create!(
          content: "Payouts automatically paused due to chargeback rate.",
          comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
          author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate]
        )

        visit settings_payments_path

        expect(page).to have_status(text: "We hold 25% in reserve because your chargeback rate exceeded 1.5%. You can still receive eligible payouts.")
        expect(page).not_to have_text("paused for a security review")

        within_section "Payout schedule", section_element: :section do
          # The creator can still pause on top of the reserve hold, and the switch says what is
          # true of their own pause rather than standing in for the hold.
          expect(page).to have_field("Pause payouts", disabled: false, checked: false)
        end
      end

      it "shows the warning notice when payouts are paused by the user" do
        user.update!(payouts_paused_by_user: true)
        visit settings_payments_path

        expect(page).to have_status(text: "You have paused your payouts.")
      end

      it "does not suggest the pause toggle will resume payouts while the account is under review" do
        user.put_on_probation!(author_name: "test")
        user.update!(payouts_paused_by_user: true)
        visit settings_payments_path

        expect(page).to have_status(text: "You have paused your payouts.")
        expect(page).to have_status(text: "Your account is under review and payouts are on hold until it's resolved. We're reviewing it because our team is looking at activity on your account before releasing your payouts.")
        expect(page).not_to have_text("Use the pause payouts toggle below to resume.")
      end
    end

    describe "account status" do
      it "renders compliance actions as direct linked instructions" do
        request = create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::TAX_ID)
        request.verification_error = { "message" => "Please provide your tax ID" }
        request.save!
        visit settings_payments_path

        within_section "Account status", section_element: :section do
          expect(page).to have_text("Please provide your tax ID.")
          expect(page).to have_link("contact support", href: help_center_root_path)
          expect(page).not_to have_text("Action needed")
        end
      end
    end

    describe "pausing payouts" do
      it "allows enabling and disabling payouts" do
        visit settings_payments_path

        within_section "Payout schedule", section_element: :section do
          check "Pause payouts", unchecked: true
        end
        click_on "Update settings"

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(user.reload.payouts_paused_by_user?).to be true

        refresh

        within_section "Payout schedule", section_element: :section do
          uncheck "Pause payouts", checked: true
        end
        click_on "Update settings"

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(user.reload.payouts_paused_by_user?).to be false
      end

      context "when a chargeback-rate hold applies" do
        before do
          user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
          user.comments.create!(
            content: "Payouts automatically paused due to chargeback rate.",
            comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
            author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate]
          )
        end

        it "lets a seller who also paused their payouts turn their own pause off" do
          user.update!(payouts_paused_by_user: true)
          visit settings_payments_path

          expect(page).to have_status(text: "turn off Pause payouts below and select Update settings")
          within_section "Payout schedule", section_element: :section do
            uncheck "Pause payouts", checked: true
          end
          click_on "Update settings"

          expect(page).to have_alert(text: "Thanks! You're all set.")
          expect(user.reload.payouts_paused_by_user?).to be false
          expect(user.chargeback_rate_payout_reserve_active?).to be true

          refresh

          expect(page).to have_status(text: "We hold 25% in reserve")
          within_section "Payout schedule", section_element: :section do
            expect(page).to have_field("Pause payouts", disabled: false, checked: false)
          end
        end

        it "lets the seller set their own pause on top of the hold, shown off until they do" do
          visit settings_payments_path

          within_section "Payout schedule", section_element: :section do
            expect(page).to have_field("Pause payouts", disabled: false, checked: false)
            check "Pause payouts"
          end
          click_on "Update settings"

          expect(page).to have_alert(text: "Thanks! You're all set.")
          expect(user.reload.payouts_paused_by_user?).to be true
          expect(user.chargeback_rate_payout_reserve_active?).to be false
        end
      end

      it "keeps the toggle locked for a security hold even when the seller also paused their payouts" do
        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM, payouts_paused_by_user: true)
        visit settings_payments_path

        within_section "Payout schedule", section_element: :section do
          expect(page).to have_field("Pause payouts", disabled: true, checked: true)
        end
      end

      it "disables the toggle when payouts are paused internally by admin" do
        user.update!(payouts_paused_internally: true)
        visit settings_payments_path

        within_section "Payout schedule", section_element: :section do
          toggle = find_field("Pause payouts", disabled: true, checked: false)
          toggle.hover
          expect(toggle).to have_tooltip(text: "Your payouts have been paused by Gumroad.")
        end
      end

      it "does not expose the admin pause reason in the toggle tooltip" do
        user.update!(payouts_paused_internally: true, payouts_paused_by: User.last.id)
        user.comments.create!(
          author_id: User.last.id,
          content: "Chargeback rate is too high.",
          comment_type: Comment::COMMENT_TYPE_PAYOUTS_PAUSED
        )

        visit settings_payments_path

        within_section "Payout schedule", section_element: :section do
          toggle = find_field("Pause payouts", disabled: true, checked: false)
          toggle.hover
          expect(toggle).to have_tooltip(text: "Your payouts have been paused by Gumroad.")
          expect(toggle).not_to have_tooltip(text: "Chargeback rate is too high")
        end
      end

      it "disables the toggle when payouts are paused internally by Stripe" do
        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)
        visit settings_payments_path

        within_section "Payout schedule", section_element: :section do
          toggle = find_field("Pause payouts", disabled: true, checked: false)
          toggle.hover
          expect(toggle).to have_tooltip(text: "Your payouts have been paused by Stripe.")
        end
      end

      it "disables the toggle when payouts are paused internally by the system" do
        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        visit settings_payments_path

        within_section "Payout schedule", section_element: :section do
          toggle = find_field("Pause payouts", disabled: true, checked: false)
          toggle.hover
          expect(toggle).to have_tooltip(text: "Your payouts have been paused for a security review.")
        end
      end
    end

    describe "minimum payout threshold" do
      it "allows updating the payout threshold" do
        visit settings_payments_path

        field = find_field("Minimum payout threshold", with: "100")
        field.fill_in(with: "50", fill_options: { clear: :backspace })

        expect(field["aria-invalid"]).to eq("true")
        expect(page).to have_text("The minimum payout threshold for United States is $100.")
        expect(page).to have_button("Update settings", disabled: true)

        field.fill_in(with: "150")
        expect(field["aria-invalid"]).to eq("false")
        expect(page).to have_text("The minimum payout threshold for United States is $100.")

        click_on "Update settings"

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(user.reload.minimum_payout_amount_cents).to eq(15_000)
      end

      context "when the user is in a cross-border payout country" do
        let!(:compliance_info) { create(:user_compliance_info_korea, user:, phone: "+821012345678") }

        before do
          user.active_bank_account.mark_deleted!
          create(:korea_bank_account, user:)
          # Saving settings creates the Stripe account; test-mode Stripe rejects the recipient agreement for KR.
          allow(StripeMerchantAccountManager).to receive(:create_account)
        end

        it "shows the minimum payout threshold for the country" do
          visit settings_payments_path

          field = find_field("Minimum payout threshold", with: "100")
          field.fill_in(with: "50", fill_options: { clear: :backspace })

          expect(field["aria-invalid"]).to eq("true")
          expect(page).to have_text("The minimum payout threshold for South Korea is $100.")
          expect(page).to have_button("Update settings", disabled: true)

          field.fill_in(with: "150")
          expect(field["aria-invalid"]).to eq("false")
          expect(page).to have_text("The minimum payout threshold for South Korea is $100.")

          click_on "Update settings"

          expect(page).to have_alert(text: "Thanks! You're all set.")
          expect(user.reload.minimum_payout_amount_cents).to eq(15_000)
        end

        it "loads the raw stored payout threshold in the form field, not the effective minimum" do
          user.update!(payout_threshold_cents: 5000)

          visit settings_payments_path

          field = find_field("Minimum payout threshold")
          expect(field.value).to eq("50")

          fill_in "Minimum payout threshold", with: "105", fill_options: { clear: :backspace }

          click_on "Update settings"

          expect(page).to have_alert(text: "Thanks! You're all set.")
          expect(user.reload.payout_threshold_cents).to eq(10_500)
        end
      end
    end

    describe "payout frequency" do
      it "allows updating the payout frequency" do
        visit settings_payments_path

        expect(page).to have_select("Schedule", selected: "Weekly")
        select "Monthly", from: "Schedule"

        click_on "Update settings"

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(user.reload.payout_frequency).to eq(User::PayoutSchedule::MONTHLY)

        refresh

        expect(page).to have_select("Schedule", selected: "Monthly")
        select "Quarterly", from: "Schedule"

        click_on "Update settings"

        expect(page).to have_alert(text: "Thanks! You're all set.")
        expect(user.reload.payout_frequency).to eq(User::PayoutSchedule::QUARTERLY)
      end
    end
  end
end
