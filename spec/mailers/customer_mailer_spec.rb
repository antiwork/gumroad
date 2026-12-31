# frozen_string_literal: true

require "spec_helper"

describe CustomerMailer do
  describe "receipt" do
    subject(:mail) do
      user = create(:user, email: "bob@gumroad.com", name: "bob walsh")
      link = create(:product, user:)

      @purchase = create(:purchase, link:, seller: link.user, email: "to@example.org")
      @purchase.create_url_redirect!

      user_2 = create(:user, email: "bobby@gumroad.com")
      link_2 = create(:product, user: user_2)
      @purchase_2 = create(:purchase, link: link_2, seller: link_2.user)
      @purchase_2.create_url_redirect!

      CustomerMailer.receipt(@purchase.id)
    end

    it "renders the headers for a receipt" do
      expect(mail.subject).to eq "You bought #{@purchase.link.name}!"
      expect(mail.to).to eq(["to@example.org"])
      expect(mail[:from].value).to eq("#{@purchase.link.user.name} <noreply@#{CUSTOMERS_MAIL_DOMAIN}>")
      expect(mail[:reply_to].value).to eq("bob@gumroad.com")
    end

    it "titles the HTML document with the subject" do
      expect(Nokogiri::HTML(mail.html_body.decoded).at_css("head title").text).to eq("You bought #{@purchase.link.name}!")
    end

    context "with a free purchase from a new seller (gp#4366)" do
      let(:seller) { create(:user, email: "new-seller@example.com", name: "Alex") }
      let(:product) { create(:product, user: seller, price_cents: 0, name: "Starter Pack") }

      def receipt_for(email:, product_name: nil, seller_name: nil)
        product.update!(name: product_name) if product_name
        seller.update_columns(name: seller_name) if seller_name
        purchase = create(:free_purchase, link: product, seller:, email:)
        described_class.receipt(purchase.id)
      end

      it "skips the email to a gumroad.com address" do
        expect(receipt_for(email: "staff@gumroad.com").message).to be_a(ActionMailer::Base::NullMail)
      end

      it "skips the email when the seller name poses as Gumroad staff" do
        expect(receipt_for(email: "buyer@example.com", seller_name: "Gumroad Security Team").message).to be_a(ActionMailer::Base::NullMail)
      end

      it "sends a normal free receipt to an outside buyer" do
        expect(receipt_for(email: "buyer@example.com").subject).to eq("You got Starter Pack!")
      end

      it "sends once the seller is established" do
        seller.update_columns(created_at: 60.days.ago)
        expect(receipt_for(email: "staff@gumroad.com").to).to eq(["staff@gumroad.com"])
      end

      it "always sends a paid receipt" do
        product.update!(price_cents: 500)
        purchase = create(:purchase, link: product, seller:, email: "staff@gumroad.com")
        expect(described_class.receipt(purchase.id).to).to eq(["staff@gumroad.com"])
      end
    end

    context "when the purchase belongs to a two-purchase charge" do
      let(:seller) { create(:named_seller) }
      let(:purchase) { create(:purchase, link: create(:product, user: seller, name: "Paid edition"), seller:, email: "buyer@example.com") }
      let(:purchase_two) { create(:purchase, link: create(:product, user: seller, name: "Free edition"), seller:, email: purchase.email) }
      let!(:charge) { create(:charge, purchases: [purchase, purchase_two], seller:) }
      let!(:split_receipt) { create(:customer_email_info, purchase:, email_name: SendgridEventInfo::RECEIPT_MAILER_METHOD) }

      it "renders only the selected purchase after split receipts were sent" do
        rendered = described_class.receipt(purchase.id)

        expect(purchase.split_charge_receipt_sent?).to be(true)
        expect(rendered.subject).to eq("You bought Paid edition!")
        expect(rendered.subject).not_to include("Free edition")
      end

      it "keeps a historical charge-keyed receipt combined" do
        split_receipt.destroy!
        create(:customer_email_info, purchase: nil, email_name: SendgridEventInfo::RECEIPT_MAILER_METHOD,
                                     email_info_charge_attributes: { charge_id: charge.id })

        rendered = described_class.receipt(purchase.id)

        expect(purchase.split_charge_receipt_sent?).to be(false)
        expect(rendered.subject).to eq("You bought Paid edition and Free edition")
      end

      it "links each split receipt to the receipt page for the whole order" do
        rendered = described_class.receipt(purchase.id, single_purchase: true)

        expect(rendered.html_body).to have_link("View every item in this order", href: receipt_purchase_url(purchase.external_id, host: UrlService.domain_with_protocol))
      end

      it "omits the whole-order link when the items went to different buyer emails" do
        purchase_two.update!(email: "another-buyer@example.com")

        rendered = described_class.receipt(purchase.id, single_purchase: true)

        expect(rendered.html_body).not_to have_link("View every item in this order")
      end
    end

    context "when the charge has no successful purchases" do
      let(:seller) { create(:named_seller) }
      let(:product) { create(:product, user: seller) }
      let(:failed_purchase) { create(:failed_purchase, link: product, seller:) }
      let!(:charge) { create(:charge, purchases: [failed_purchase], seller:) }

      it "renders nothing instead of raising mid-render" do
        rendered = described_class.receipt(failed_purchase.id)

        expect(rendered.message).to be_a(ActionMailer::Base::NullMail)
      end
    end

    context "when support email exists" do
      subject(:mail) do
        user = create(:user, email: "bob@gumroad.com", name: "bob walsh")
        link = create(:product, user:, support_email: "support@example.com")

        @purchase = create(:purchase, link:, seller: link.user, email: "to@example.org")
        @purchase.create_url_redirect!

        CustomerMailer.receipt(@purchase.id)
      end

      it "uses correct support email" do
        expect(mail[:reply_to].value).to eq("support@example.com")
      end
    end

    it "renders the headers with UrlRedirect" do
      user = create(:user, email: "bob@gumroad.com", name: "bob walsh, LLC")
      link = create(:product, user:)
      purchase = create(:purchase, link:, seller: link.user)
      purchase.create_url_redirect!
      mail = CustomerMailer.receipt(purchase.id)
      expect(mail[:from].value).to eq("\"#{user.name}\" <noreply@#{CUSTOMERS_MAIL_DOMAIN}>")
      expect(mail[:reply_to].value).to eq("bob@gumroad.com")
    end

    # United Internet (web.de/GMX) policy-blocks the SES IPs Resend sends from,
    # so receipts to buyers there must always go via SendGrid — even when the
    # Router would have picked Resend. See gumroad-private#1462.
    context "when the buyer is at a United Internet domain (web.de/GMX)" do
      it "delivers via SendGrid even when the Router would pick Resend, and attributes the header to SendGrid" do
        allow(MailerInfo::Router).to receive(:determine_email_provider).and_return(MailerInfo::EMAIL_PROVIDER_RESEND)

        purchase = create(:purchase, email: "buyer@web.de")
        purchase.create_url_redirect!

        mail = CustomerMailer.receipt(purchase.id)
        expect(mail.delivery_method.settings[:address]).to eq(SENDGRID_SMTP_ADDRESS)
        expect(mail.header[MailerInfo.header_name(:email_provider)].value).to eq(MailerInfo::EMAIL_PROVIDER_SENDGRID)
      end
    end

    context "when the buyer is not at a United Internet domain" do
      it "uses the provider the Router picks and attributes the header accordingly" do
        allow(MailerInfo::Router).to receive(:determine_email_provider).and_return(MailerInfo::EMAIL_PROVIDER_RESEND)

        purchase = create(:purchase, email: "buyer@gmail.com")
        purchase.create_url_redirect!

        mail = CustomerMailer.receipt(purchase.id)
        expect(mail.delivery_method.settings[:address]).to eq(RESEND_SMTP_ADDRESS)
        expect(mail.header[MailerInfo.header_name(:email_provider)].value).to eq(MailerInfo::EMAIL_PROVIDER_RESEND)
      end
    end

    context "when user name contains special characters" do
      before do
        @user = create(:user)
        @product = create(:product, user: @user)
        @purchase = create(:purchase, link: @product, seller: @product.user)
        @purchase.create_url_redirect!
      end

      context "with Spanish letters" do
        it "sets the FROM name to the creator's name" do
          @user.update!(name: "Juan Girão")
          mail = CustomerMailer.receipt(@purchase.id)
          expect(mail.header.to_s).to include(Mail::Address.new("#{@user.name} <noreply@staging.customers.gumroad.com>").encoded)
        end

        context "and symbols" do
          it "sets the FROM name to 'Gumroad'" do
            @user.update!(name: "Juan Girão @ Gumroad")
            mail = CustomerMailer.receipt(@purchase.id)
            expect(mail.header.to_s).to include("From: Gumroad <noreply@staging.customers.gumroad.com>")
          end
        end
      end

      context "with Romanian letters" do
        it "sets the FROM name to the creator's name" do
          @user.update!(name: "Ștefan Opriță")
          mail = CustomerMailer.receipt(@purchase.id)
          expect(mail.header.to_s).to include(Mail::Address.new("#{@user.name} <noreply@staging.customers.gumroad.com>").encoded)
        end

        context "and symbols" do
          it "sets the FROM name to 'Gumroad'" do
            @user.update!(name: "Ștefan Opriță @ Gumroad")
            mail = CustomerMailer.receipt(@purchase.id)
            expect(mail.header.to_s).to include("From: Gumroad <noreply@staging.customers.gumroad.com>")
          end
        end
      end

      context "with Asian letters" do
        it "sets the FROM name to the creator's name" do
          @user.update!(name: "ゆうさん")
          mail = CustomerMailer.receipt(@purchase.id)
          expect(mail.header.to_s).to include(Mail::Address.new("#{@user.name} <noreply@staging.customers.gumroad.com>").encoded)
        end

        context "and symbols" do
          it "sets the FROM name to the creator's name" do
            @user.update!(name: "ゆうさん @ Gumroad")
            mail = CustomerMailer.receipt(@purchase.id)
            expect(mail.header.to_s).to include(Mail::Address.new("#{@user.name} <noreply@staging.customers.gumroad.com>").encoded)
          end
        end
      end

      context "with ASCII symbols" do
        it "wraps creator name in quotes" do
          @user.update!(name: "Gumbot @ Gumroad")
          mail = CustomerMailer.receipt(@purchase.id)
          expect(mail.header.to_s).to include("From: \"Gumbot @ Gumroad\" <noreply@staging.customers.gumroad.com>")
        end
      end

      context "with new line characters and leading blank spaces" do
        it "deletes the new lines and strips whitespaces from the creator name" do
          @user.update!(name: "   \nGumbot\n Generalist @ Gumroad   ")
          mail = CustomerMailer.receipt(@purchase.id)
          expect(mail.header.to_s).to include("From: \"Gumbot Generalist @ Gumroad\" <noreply@staging.customers.gumroad.com>")
        end
      end
    end

    it "has no-reply when creator uses messaging" do
      product = create(:product, user: create(:user))
      mail = CustomerMailer.receipt(create(:purchase, link: product).id)
      expect(mail[:from].value).to match("noreply@#{CUSTOMERS_MAIL_DOMAIN}")
    end

    it "renders the body" do
      expect(mail.html_body.sanitized).to match(@purchase.link_name)
      expect(mail.html_body.sanitized).to have_text(
        "All charges are processed in United States Dollars. " +
        "Your bank or financial institution may apply their own fees for currency conversion."
      )
      expect(mail.html_body.sanitized).to have_text("The charge will be listed as GUMRD.COM* on your credit card statement.")
    end

    it "renders persisted buyer-presentment amounts" do
      user = create(:user, email: "bob@gumroad.com", name: "bob walsh")
      product = create(:product, user:, name: "Digital product")
      merchant_account = MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) ||
                         create(:merchant_account, user: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id)
      purchase = create(:purchase,
                        link: product,
                        seller: product.user,
                        merchant_account:,
                        email: "to@example.org",
                        price_cents: 1_744,
                        displayed_price_cents: 1_744,
                        tax_cents: 254,
                        total_transaction_cents: 1_998,
                        was_purchase_taxable: true)
      purchase.create_url_redirect!
      charge = create(:charge, seller: product.user, purchases: [purchase], amount_cents: 1_998)
      charge_presentment = create(:charge_presentment, charge:, presentment_total_cents: 24_98)
      create(:purchase_presentment,
             purchase:,
             charge_presentment:,
             presentment_price_cents: 21_80,
             presentment_tip_cents: 0,
             presentment_seller_tax_cents: 0,
             presentment_gumroad_tax_cents: 3_18,
             presentment_shipping_cents: 0,
             presentment_total_cents: 24_98)

      mail = CustomerMailer.receipt(purchase.id)

      expect(mail.html_body.sanitized).to have_text("CAD$21.80")
      expect(mail.html_body.sanitized).to have_text("CAD$24.98")
      expect(mail.html_body.sanitized).not_to have_text("All charges are processed in United States Dollars")
    end

    it "has the right subject for a purchase" do
      expect(mail.subject).to match(/^You bought /)
    end

    context "when the purchase is free" do
      let(:seller) { create(:user, email: "alice@gumroad.com", name: "alice nguyen") }
      let(:product) { create(:product, user: seller, price_cents: 0) }
      let(:purchase) do
        create(:purchase, link: product, seller:, email: "buyer@example.com", price_cents: 0, stripe_transaction_id: nil, stripe_fingerprint: nil, purchaser: create(:user))
      end

      before do
        purchase.create_url_redirect!
      end

      it "has the right subject" do
        expect(CustomerMailer.receipt(purchase.id).subject).to match(/^You got /)
      end

      it "does not include generate invoice section" do
        mail = CustomerMailer.receipt(purchase.id)
        expect(mail.html_body.encoded).not_to have_link("Generate invoice")
      end

      it "keeps the order ID and date but omits the $0 total" do
        body = CustomerMailer.receipt(purchase.id).html_body.sanitized
        expect(body).to have_text("Order ID: #{purchase.external_id_for_invoice}")
        expect(body).to have_text("Order date:")
        expect(body).not_to have_text("Total:")
      end
    end

    it "has the right subject for a rental purchase" do
      user = create(:user, email: "alice@gumroad.com", name: "alice nguyen")
      link = create(:product_with_video_file, user:, purchase_type: :buy_and_rent, price_cents: 500, rental_price_cents: 0)
      purchase = create(:purchase, link:, seller: user, email: "somewhere@gumroad.com", price_cents: 0, stripe_transaction_id: nil,
                                   stripe_fingerprint: nil, is_rental: true)
      purchase.create_url_redirect!
      expect(CustomerMailer.receipt(purchase.id).subject).to match(/^You rented /)
    end

    it "has the right subject for an original subscription purchase" do
      purchase = create(:membership_purchase)

      purchase.create_url_redirect!
      expect(CustomerMailer.receipt(purchase.id).subject).to match(/^You've subscribed to /)
    end

    context "when the purchase is for a recurring subscription" do
      let(:purchase) { create(:recurring_membership_purchase) }
      subject(:mail) { CustomerMailer.receipt(purchase.id) }

      before do
        purchase.create_url_redirect!
      end


      it "has the right subject for a recurring subscription purchase" do
        expect(mail.subject).to match(/^Recurring charge for /)
      end

      it "has the right subject for a subscription upgrade purchase" do
        purchase.is_upgrade_purchase = true
        purchase.save!

        expect(mail.subject).to match(/^You've upgraded your membership for /)
      end

      it "includes recurring subscription specific content" do
        mail = CustomerMailer.receipt(purchase.id)
        expect(mail.html_body.sanitized).to have_text("Thank you for your payment!")
        expect(mail.html_body.sanitized).to include(
          "We have successfully processed the payment for your recurring subscription to"
        )
        expect(mail.html_body.sanitized).to have_text(
          "You will be charged once a month. " \
          "If you would like to manage your membership you can visit subscription settings."
        )
      end
    end

    it "does not have the download link in the receipt if link has no content" do
      user = create(:user)
      link = create(:product, user:)
      purchase = create(:purchase, link:, seller: link.user)
      purchase.url_redirect = UrlRedirect.create!(purchase:, link:)
      purchase.save

      mail = CustomerMailer.receipt(purchase.id)
      expect(mail.html_body.sanitized).to_not match("Download")
    end

    describe "Recommended products section" do
      let(:seller) { create(:named_seller) }
      let(:product) { create(:product, user: seller, name: "Digital product") }
      let(:purchase) do
        create(
          :purchase,
          link: product,
          seller:,
          price_cents: 14_99,
          created_at: DateTime.parse("January 1, 2023")
        )
      end

      context "when there are no recommended products" do
        it "doesn't include recommended products section" do
          mail = CustomerMailer.receipt(purchase.id)
          expect(mail.html_body.sanitized).not_to have_text("Customers who bought this item also bought")
        end
      end

      context "when there are recommended products" do
        let(:recommended_seller) { create(:recommendable_user, name: "Recommended seller") }
        let(:recommendable_products) do
          products = create_list(
            :product,
            4,
            :with_films_taxonomy,
            user: recommended_seller,
            name: "Recommended product",
            price_cents: 9_99,
          )
          products.each { create(:purchase, link: _1, created_at: 1.week.ago) }
          products.each(&:reload)
        end
        let!(:affiliate) do
          create(
            :direct_affiliate,
            seller: recommended_seller,
            products: recommendable_products,
            affiliate_user: create(:user),
          )
        end
        let!(:product_review_stat) do
          create(
            :product_review_stat,
            link: recommendable_products.first,
            reviews_count: 2,
            average_rating: 4.5,
            ratings_of_four_count: 1,
            ratings_of_five_count: 1,
          )
        end

        before do
          purchase.update!(purchaser: create(:user))
          seller.update!(recommendation_type: User::RecommendationType::GUMROAD_AFFILIATES_PRODUCTS)
        end

        it "includes four recommended products in two rows" do
          expect(RecommendedProductsService).to receive(:fetch).with(
            {
              model: "sales",
              ids: [purchase.link.id],
              exclude_ids: [purchase.link.id],
              number_of_results: RecommendedProducts::BaseService::NUMBER_OF_RESULTS,
              user_ids: nil,
            }
          ).and_return(Link.where(id: recommendable_products.map(&:id)))

          mail = CustomerMailer.receipt(purchase.id)

          expect(mail.html_body.sanitized).to have_text("Customers who bought this item also bought")
          expect(mail.html_body.sanitized).to have_text("$9.99")

          html = Nokogiri::HTML(mail.html_body.decoded)
          rows = html.css("table.product-grid tr")
          expect(rows.map { _1.xpath("./td").size }).to eq([2, 2])
          expect(rows.map { _1.css(".product-card").size }).to eq([2, 2])
          expect(html.css(".product-card h4 a").map { _1["href"] }).to all(be_present)
          expect(html.css(".rating").map { _1.text.squish }).to eq(["★ 4.5 (2)"])
        end
      end
    end

    context "with membership purchase" do
      let(:product) { create(:membership_product) }
      let(:purchase) do
        create(
          :membership_purchase,
          link: product,
          price_cents: 1998,
          created_at: DateTime.parse("January 1, 2023"),
        )
      end

      before do
        purchase.create_url_redirect!
      end

      it "has the view content link in the receipt for a membership product" do
        mail = CustomerMailer.receipt(purchase.id)
        expect(mail.html_body.sanitized).to match("View content")
      end

      context "when is original purchase" do
        before do
          purchase.update!(is_original_subscription_purchase: true)
        end

        it "has the view content button and details" do
          mail = CustomerMailer.receipt(purchase.id)
          expect(mail.html_body.sanitized).to match("View content")
        end
      end

      it "renders subscription receipt" do
        mail = CustomerMailer.receipt(purchase.id)

        expect(mail.html_body.sanitized).to have_text(
          "All charges are processed in United States Dollars. " +
          "Your bank or financial institution may apply their own fees for currency conversion."
        )
        expect(mail.html_body.sanitized).to have_text("The charge will be listed as GUMRD.COM* on your credit card statement.")
        expect(mail.html_body.sanitized).to have_text("Today's payment The Works of Edgar Gumstein $19.98 Generate invoice")
        expect(mail.html_body.encoded).to have_link("Generate invoice")
        expect(mail.html_body.sanitized).to have_text("Upcoming payment The Works of Edgar Gumstein $19.98 on Feb 1, 2023")
        expect(mail.html_body.sanitized).to have_text("Payment method VISA *4062")
        expect(mail.html_body.encoded).to have_link("View content")

        expect(mail.html_body.sanitized).to have_text("You will be charged once a month. If you would like to manage your membership you can visit subscription settings.")
        expect(mail.html_body.encoded).to have_link("Generate invoice")
      end

      context "with tax charge" do
        before do
          purchase.update!(was_purchase_taxable: true, tax_cents: 254, price_cents: 1_744, displayed_price_cents: 1_744)
        end

        it "renders tax amount" do
          mail = CustomerMailer.receipt(purchase.id)

          expect(mail.html_body.sanitized).to have_text("Today's payment The Works of Edgar Gumstein $17.44")
          expect(mail.html_body.sanitized).to have_text("Sales tax (included) $2.54")
          expect(mail.html_body.sanitized).to have_text("Amount paid $19.98")
          expect(mail.html_body.encoded).to have_link("Generate invoice")
          expect(mail.html_body.sanitized).to have_text("Upcoming payment The Works of Edgar Gumstein $19.98 on Feb 1, 2023")
          expect(mail.html_body.sanitized).to have_text("Payment method VISA *4062")
        end

        context "with shipping charge" do
          before do
            purchase.update!(
              shipping_cents: 499,
              total_transaction_cents: purchase.total_transaction_cents + 499
            )
          end

          it "renders shipping amount" do
            mail = CustomerMailer.receipt(purchase.id)

            expect(mail.html_body.sanitized).to have_text("Today's payment The Works of Edgar Gumstein $17.44")
            expect(mail.html_body.sanitized).to have_text("Shipping $4.99")
            expect(mail.html_body.sanitized).to have_text("Sales tax (included) $2.54")
            expect(mail.html_body.sanitized).to have_text("Amount paid $24.97")
            expect(mail.html_body.encoded).to have_link("Generate invoice")
            expect(mail.html_body.sanitized).to have_text("The Works of Edgar Gumstein $24.97 on Feb 1, 2023")
          end

          context "when purchase is in EUR" do
            before do
              purchase.link.default_price.update!(currency: Currency::EUR)
              purchase.link.update!(price_currency_type: Currency::EUR)
              purchase.update!(
                displayed_price_currency_type: Currency::EUR,
                rate_converted_to_usd: 1.07,
                displayed_price_cents: 1_866 # 17.44 * 1.07
              )
            end

            it "renders correct amounts" do
              mail = CustomerMailer.receipt(purchase.id)

              expect(mail.html_body.sanitized).to have_text("Today's payment The Works of Edgar Gumstein $17.44")
              expect(mail.html_body.sanitized).to have_text("Shipping $4.99")
              expect(mail.html_body.sanitized).to have_text("Sales tax (included) $2.54")
              expect(mail.html_body.sanitized).to have_text("Amount paid $24.97")
              expect(mail.html_body.encoded).to have_link("Generate invoice")
              expect(mail.html_body.sanitized).to have_text("The Works of Edgar Gumstein €26.72 on Feb 1, 2023") # 24.97 * 1.07
            end
          end
        end
      end

      context "with free trial membership purchase" do
        let(:purchase) do
          create(
            :free_trial_membership_purchase,
            price_cents: 3_00,
            created_at: Date.new(2023, 1, 1),
          )
        end

        it "renders payment details" do
          purchase.subscription.update!(free_trial_ends_at: Date.new(2023, 1, 8))
          mail = CustomerMailer.receipt(purchase.id)

          expect(mail.html_body.sanitized).to have_text("Your free trial has begun!")
          expect(mail.html_body.sanitized).to have_text("Today's payment The Works of Edgar Gumstein $0")
          expect(mail.html_body.sanitized).to have_text("Upcoming payment The Works of Edgar Gumstein $3 on Jan 8, 2023")
          expect(mail.html_body.encoded).not_to have_link("Generate invoice")
        end
      end

      context "with free membership purchase" do
        let(:product) { create(:membership_product, price_cents: 0) }
        let(:purchase) { create(:membership_purchase, link: product, price_cents: 0, stripe_transaction_id: nil, stripe_fingerprint: nil) }

        it "omits the payment details and keeps the subscription settings link" do
          mail = CustomerMailer.receipt(purchase.id)

          expect(mail.html_body.sanitized).to have_text("Your free membership renews once a month. If you would like to manage your membership you can visit subscription settings.")
          expect(mail.html_body.encoded).to have_link("subscription settings")
          expect(mail.html_body.sanitized).to have_text("Your free membership renews once a month. Manage membership")
          expect(mail.html_body.sanitized).not_to have_text("Today's payment")
          expect(mail.html_body.sanitized).not_to have_text("Upcoming payment")
          expect(mail.html_body.sanitized).not_to have_text("All charges are processed in United States Dollars")
          expect(mail.html_body.encoded).not_to have_link("Generate invoice")
        end
      end

      context "with membership made free by a legacy uncached discount" do
        let(:purchase) { create(:membership_purchase, link: product, price_cents: 0, offer_code: create(:offer_code, user: product.user, products: [product], amount_cents: 1_998)) }

        before do
          purchase.purchase_offer_code_discount&.destroy!
          purchase.reload
        end

        it "treats the membership as free" do
          expect(purchase.subscription.renewal_pre_discount_total_cents).to be_positive

          mail = CustomerMailer.receipt(purchase.id)
          expect(mail.html_body.sanitized).to have_text("Your free membership renews once a month. Manage membership")
          expect(mail.html_body.sanitized).not_to have_text("Upcoming payment")
          expect(mail.html_body.encoded).not_to have_link("Generate invoice")
        end
      end

      context "with a renewal made free by an expiring auto-renewal discount" do
        let(:buyer) { create(:user) }
        let(:original_purchase) { create(:membership_purchase, link: product, purchaser: buyer, email: buyer.email, price_cents: 1_998) }
        let(:purchase) { create(:membership_purchase, link: product, subscription: original_purchase.subscription, purchaser: buyer, email: buyer.email, price_cents: 0, is_original_subscription_purchase: false) }

        before do
          original_purchase.subscription.update!(user: buyer)
          create(:offer_code, user: product.user, products: [product], amount_cents: nil, amount_percentage: 100, existing_customers_only: true, ownership_products: [product], valid_at: 1.day.ago, expires_at: 1.week.from_now)
        end

        it "keeps the charge note, upcoming payment and invoice" do
          expect(purchase.subscription.reload.current_subscription_price_cents).to eq(0)

          mail = CustomerMailer.receipt(purchase.id)
          expect(mail.html_body.sanitized).to have_text("You will be charged once a month. If you would like to manage your membership you can visit subscription settings.")
          expect(mail.html_body.sanitized).to have_text("You'll be charged once a month. Manage membership")
          expect(mail.html_body.sanitized).to have_text("Upcoming payment")
          expect(mail.html_body.encoded).to have_link("Generate invoice")

          travel_to(2.weeks.from_now) { expect(purchase.subscription.reload.current_subscription_price_cents).to eq(1_998) }
        end
      end

      context "when the purchase has fixed length" do
        context "when there is at least one more remaining charge" do
          before do
            purchase.subscription.update!(charge_occurrence_count: 2)
          end

          it "renders upcoming payment information" do
            mail = CustomerMailer.receipt(purchase.id)

            expect(mail.html_body.sanitized).to have_text("Upcoming payment The Works of Edgar Gumstein: 2 of 2 $19.98 on Feb 1, 2023")
          end
        end

        context "when there are no more remaining charges" do
          before do
            purchase.subscription.update!(charge_occurrence_count: 1)
          end

          it "does not render upcoming payment information" do
            mail = CustomerMailer.receipt(purchase.id)

            expect(mail.html_body.sanitized).not_to have_text("Upcoming payment")
          end
        end
      end

      context "when the product is licensed" do
        let!(:license) { create(:license, purchase:, link: purchase.link) }

        before do
          purchase.link.update!(is_licensed: true)
        end

        it "includes license details" do
          mail = CustomerMailer.receipt(purchase.id)
          expect(mail.html_body.sanitized).to include license.serial
        end

        context "when is not the original purchase" do
          let(:recurring_membership_purchase) { create(:recurring_membership_purchase, :with_license) }

          before do
            recurring_membership_purchase.create_url_redirect!
          end

          it "does not include license details" do
            mail = CustomerMailer.receipt(recurring_membership_purchase.id)

            expect(mail.html_body.sanitized).not_to include license.serial
          end
        end

        context "when is a multi-seat license" do
          before do
            purchase.update!(
              is_multiseat_license: true,
              quantity: 2
            )
          end

          it "includes number of seats" do
            mail = CustomerMailer.receipt(purchase.id)
            expect(mail.html_body.sanitized).to have_text "Number of seats 2"
          end
        end
      end

      context "when the purchase has custom fields" do
        before do
          purchase.purchase_custom_fields << [
            build(:purchase_custom_field, name: "Field 1", value: "FIELD1_VALUE"),
            build(:purchase_custom_field, name: "Field 2", value: "FIELD2_VALUE"),
          ]
        end

        it "includes custom fields details" do
          mail = CustomerMailer.receipt(purchase.id)
          expect(mail.html_body.sanitized).to have_text "Field 1 FIELD1_VALUE"
          expect(mail.html_body.sanitized).to have_text "Field 2 FIELD2_VALUE"
        end
      end

      context "when the product requires shipping" do
        let(:shipping_details) do
          {
            full_name: "Edgar Gumstein",
            street_address: "123 Gum Road",
            country: "United States",
            state: "CA",
            zip_code: "94107",
            city: "San Francisco",
          }
        end

        before do
          purchase.link.update!(require_shipping: true)
          purchase.update!(**shipping_details)
        end

        it "includes shipping details" do
          mail = CustomerMailer.receipt(purchase.id)
          expect(mail.html_body.sanitized).to include "Shipping info"
          expect(mail.html_body.sanitized).to include "Shipping address"
          expect(mail.html_body.sanitized).to include "Edgar Gumstein"
          expect(mail.html_body.sanitized).to include "123 Gum Road"
          expect(mail.html_body.sanitized).to include "San Francisco, CA 94107"
          expect(mail.html_body.sanitized).to include "United States"
        end
      end
    end

    it "shows the custom view content text in the receipt" do
      product = create(:product_with_pdf_file)
      product.custom_view_content_button_text = "Custom Text"
      product.save!
      purchase = create(:purchase, link: product, purchaser: @user)
      create(:url_redirect, purchase:)
      mail = CustomerMailer.receipt(purchase.id)
      expect(mail.html_body.sanitized).to match("Custom Text")
    end

    it "shows the view content link in the receipt for a product having rich content" do
      product = create(:product)
      purchase = create(:purchase, link: product, purchaser: @user)
      create(:url_redirect, purchase:)
      mail = CustomerMailer.receipt(purchase.id)

      expect(mail.html_body.sanitized).to include("View content")
    end

    it "puts padding/hit-area on the download CTA anchor itself" do
      product = create(:product)
      purchase = create(:purchase, link: product)
      create(:url_redirect, purchase:)
      mail = CustomerMailer.receipt(purchase.id)
      body = mail.html_part&.decoded || mail.html_body.decoded
      html = Nokogiri::HTML(body)
      link = html.at_css("a.button.primary")

      expect(link).to be_present
      expect(link.text).to include("View content")
      expect(link["href"]).to eq(purchase.url_redirect.download_page_url)
      # A table wrapper would bring row borders and cell padding with it; the anchor is the whole button.
      expect(link.ancestors("table")).to be_empty

      inlined_link = Nokogiri::HTML(Premailer::Rails::CustomizedPremailer.new(body).to_inline_css).at_css("a.button.primary")
      declaration = ->(property) { inlined_link["style"].to_s.scan(/(?:\A|;)\s*#{property}:\s*([^;]+)/).flatten.last&.strip }
      # Not block: Gmail on iOS only makes the text of a display:block link tappable.
      expect(declaration.("display")).to eq("inline-block")
      expect(declaration.("box-sizing")).to eq("border-box")
      expect(declaration.("padding")).to match(/\A[1-9]\d*px [1-9]\d*px\z/)
    end

    it "shows a long product name in full, with the seller on its own row beneath it" do
      product = create(:product, name: "Petit et léger: Un retour vers le jardin vert | JRD-241117-11")
      purchase = create(:purchase, link: product)
      mail = CustomerMailer.receipt(purchase.id)
      body = mail.html_part&.decoded || mail.html_body.decoded

      item = Nokogiri::HTML(Premailer::Rails::CustomizedPremailer.new(body).to_inline_css).at_css("table.product")
      name = item.at_css("h4.product-name")
      seller_row = item.at_css(".product-byline")

      expect(name.text.strip).to eq(product.name)
      expect(name["style"].to_s).not_to match(/nowrap|ellipsis|overflow:\s*hidden|max-height/)
      expect(name.at_css("a")["href"]).to eq(product.long_url)
      expect(seller_row.text.strip).to eq(product.user.name_or_username)
      expect(seller_row.previous_element).to eq(name)
    end

    describe "seller branding" do
      let(:seller) { create(:named_seller, :with_avatar, name: "Maya Studio") }
      let(:product) { create(:product, user: seller) }
      let(:purchase) { create(:purchase, link: product, seller:).tap(&:create_url_redirect!) }
      let(:html) { Nokogiri::HTML(mail.html_part&.decoded || mail.html_body.decoded) }
      let(:header) { html.at_css(".email > .header") }
      let(:footer) { html.at_css(".email > .footer") }
      let(:button) { html.at_css("a.button.primary") }

      before { seller.seller_profile.update!(highlight_color: "#0057b8") }

      shared_examples "a Gumroad-branded receipt" do
        it "keeps Gumroad's wordmark in the header and the default button" do
          expect(header.at_css("a.wordmark")["href"]).to eq(root_url)
          expect(header.at_css("img")["alt"]).to eq("Gumroad")
          expect(header.text).not_to include("Maya Studio")
          expect(button.text).to eq("View content")
          expect(button["style"]).to be_nil
          expect(footer.text).not_to include("Powered by")
        end
      end

      context "when the seller_branded_receipt flag is off" do
        subject(:mail) { CustomerMailer.receipt(purchase.id) }

        it_behaves_like "a Gumroad-branded receipt"
      end

      context "when the seller_branded_receipt flag is on" do
        before { Feature.activate_user(:seller_branded_receipt, seller) }

        context "with an avatar" do
          subject(:mail) { CustomerMailer.receipt(purchase.id) }

          it "puts the seller's avatar and name in the header, their accent on the button and Gumroad in the footer" do
            brand = header.at_css("a.brand")
            expect(brand["href"]).to eq(seller.profile_url)
            expect(brand.at_css(".brand-name").text).to eq("Maya Studio")
            expect(brand.at_css("img.brand-logo")["src"]).to eq(seller.avatar_url)
            expect(header.at_css("a.wordmark")).to be_nil

            expect(button["style"]).to eq("background-color: #0057b8; color: #ffffff; border-color: #0057b8; mso-border-alt: solid #0057b8 8pt;")

            powered_by = footer.at_css("a.wordmark")
            expect(powered_by.text).to include("Powered by")
            expect(powered_by["href"]).to eq(root_url)
            expect(powered_by.at_css("img")["alt"]).to eq("Gumroad")
          end

          it "leaves the seller out of the product row, since the header already names them" do
            expect(html.at_css("table.product .product-byline")).to be_nil
          end

          it "keeps a border visible on a button whose accent matches the card" do
            seller.seller_profile.update!(highlight_color: "#ffffff")

            expect(button["style"]).to start_with("background-color: #ffffff; color: #000000; border-color: #")
            expect(button["style"]).not_to include("border-color: #ffffff")
          end
        end

        context "without an avatar" do
          subject(:mail) { CustomerMailer.receipt(purchase.id) }

          before { seller.avatar.purge }

          it "keeps Gumroad's wordmark in the header and still puts the seller's accent on the button" do
            expect(header.at_css("a.wordmark")["href"]).to eq(root_url)
            expect(header.at_css("img")["alt"]).to eq("Gumroad")
            expect(header.text).not_to include("Maya Studio")
            expect(footer.text).not_to include("Powered by")
            expect(html.at_css("table.product .product-byline").text.strip).to eq("Maya Studio")

            expect(button.text).to eq("View content")
            expect(button["style"]).to eq("background-color: #0057b8; color: #ffffff; border-color: #0057b8; mso-border-alt: solid #0057b8 8pt;")
          end
        end

        context "for a grouped receipt" do
          subject(:mail) { CustomerMailer.grouped_receipt([purchase.id]) }

          it_behaves_like "a Gumroad-branded receipt"
        end
      end
    end

    it "discloses sales tax when it was taxed" do
      user = create(:user)
      link = create(:product, user:)
      zip_tax_rate = create(:zip_tax_rate)
      purchase = create(:purchase, link:, seller: link.user, zip_tax_rate:)
      purchase.was_purchase_taxable = true
      purchase.tax_cents = 1_50
      purchase.save
      mail = CustomerMailer.receipt(purchase.id)
      expect(mail.html_body.sanitized).to match("Sales tax")
    end

    it "does not render tax or total fields if purchas was not taxed" do
      user = create(:user)
      link = create(:product, user:)
      purchase = create(:purchase, link:, seller: link.user)
      purchase.was_purchase_taxable = false
      purchase.save

      mail = CustomerMailer.receipt(purchase.id)
      expect(mail.html_body.sanitized).to_not match("Sales tax")
      expect(mail.html_body.sanitized).to_not match("Order total")
    end

    it "correctly renders variants" do
      user = create(:user)
      link = create(:product, user:)
      purchase = create(:purchase, link:, seller: link.user)
      category = create(:variant_category, title: "sizes", link:)
      variant = create(:variant, name: "small", price_difference_cents: 300, variant_category: category)
      category2 = create(:variant_category, title: "colors", link:)
      variant2 = create(:variant, name: "red", price_difference_cents: 300, variant_category: category2)
      purchase.variant_attributes << variant
      purchase.variant_attributes << variant2
      mail = CustomerMailer.receipt(purchase.id)
      expect(mail.html_body.sanitized).to match("small, red")
    end

    context "when is a test purchase" do
      let(:seller) { create(:named_seller) }
      let(:product) { create(:product, user: seller, name: "Test product") }
      let(:purchase) { create(:purchase, link: product, seller:, purchaser: seller) }

      it "renders the receipt" do
        mail = CustomerMailer.receipt(purchase.id)
        expect(mail.html_body.sanitized).to match(product.name)
        expect(mail.html_body.sanitized.include?("This was a test purchase — you have not been charged")).to be(true)
        expect(mail.subject).to eq "You bought #{product.name}!"
      end

      context "when the order also has a purchase from another seller" do
        let(:notice) { "This was a test purchase — you have not been charged" }
        let(:test_purchase) { create(:test_purchase, link: product, seller:) }
        let(:other_product) { create(:product, name: "Other product") }
        let(:other_purchase) { create(:purchase, link: other_product, seller: other_product.user, purchaser: seller) }

        def receipt_text_for(purchase)
          CustomerMailer.receipt(nil, purchase.charge.id).html_body.sanitized
        end

        [true, false].each do |test_purchase_first|
          it "shows the notice only on the test purchase's receipt when the test purchase is #{test_purchase_first ? "first" : "last"}" do
            purchases = test_purchase_first ? [test_purchase, other_purchase] : [other_purchase, test_purchase]
            order = create(:order, purchaser: seller, purchases:)
            purchases.each { create(:charge, order:, seller: _1.seller, purchases: [_1], merchant_account: nil) }

            expect(receipt_text_for(test_purchase.reload)).to include(product.name, notice)

            other_receipt = receipt_text_for(other_purchase.reload)
            expect(other_receipt).to include(other_product.name)
            expect(other_receipt).not_to include(notice)
          end
        end
      end
    end

    describe "shipping display" do
      describe "product with shipping" do
        let(:product) { create(:physical_product) }
        let(:purchase) { create(:physical_purchase, link: product) }

        before do
          purchase.shipping_cents = 20_00
          purchase.save!
        end

        it "shows the shipping line item in the receipt" do
          mail = CustomerMailer.receipt(purchase.id)
          expect(mail.html_body.sanitized).to match("Shipping")
        end
      end

      describe "product without shipping" do
        let(:product) { create(:product) }
        let(:purchase) { create(:purchase, link: product) }

        it "does not show the shipping line item in the receipt" do
          mail = CustomerMailer.receipt(purchase.id)
          expect(mail.html_body.sanitized).to_not match("Shipping")
        end
      end
    end

    context "when the purchase has a refund policy" do
      let(:purchase) { create(:purchase) }

      before do
        purchase.create_purchase_refund_policy!(
          title: ProductRefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS[30],
          max_refund_period_in_days: 30,
          fine_print: "This is the fine print.",
        )
      end

      it "includes the refund policy" do
        mail = CustomerMailer.receipt(purchase.id)

        expect(mail.html_body.sanitized).to include("30-day money back guarantee")
        expect(mail.html_body.sanitized).to include("This is the fine print.")
      end

      it "keeps a policy without fine print as an ordinary row, not a group heading" do
        purchase.purchase_refund_policy.update!(fine_print: nil)
        html = Nokogiri::HTML(CustomerMailer.receipt(purchase.id).html_body.decoded)

        label = html.css("table.details th").find { _1.text.strip == "30-day money back guarantee" }
        expect(label["class"]).to be_nil
        expect(label["colspan"]).to be_nil
      end
    end

    describe "subscription with limited duration discount" do
      let(:purchase) do
        create(
          :membership_purchase,
          price_cents: 500,
          created_at: DateTime.parse("January 1, 2023"),
        )
      end

      before do
        purchase.create_purchase_offer_code_discount(
          offer_code: create(:offer_code, user: purchase.seller, products: [purchase.link]),
          offer_code_amount: 100,
          offer_code_is_percent: false,
          pre_discount_minimum_price_cents: 600,
          duration_in_billing_cycles: 1
        )
        purchase.create_url_redirect!
      end

      context "when the discount's duration has elapsed" do
        it "includes the correct payment amounts" do
          mail = CustomerMailer.receipt(purchase.id)
          expect(mail.html_body.sanitized).to have_text("Today's payment")
          expect(mail.html_body.sanitized).to have_text("The Works of Edgar Gumstein $5")
          expect(mail.html_body.sanitized).to have_text("Upcoming payment")
          expect(mail.html_body.sanitized).to have_text("The Works of Edgar Gumstein $6 on Feb 1, 2023")
        end

        context "when the purchase includes tax" do
          before do
            allow_any_instance_of(SalesTaxCalculator).to receive_message_chain(:calculate, :tax_cents).and_return(100)
          end

          it "includes the correct payment amounts" do
            mail = CustomerMailer.receipt(purchase.id)
            expect(mail.html_body.sanitized).to have_text("Today's payment")
            expect(mail.html_body.sanitized).to have_text("The Works of Edgar Gumstein $5")
            expect(mail.html_body.sanitized).to have_text("Upcoming payment")
            expect(mail.html_body.sanitized).to have_text("The Works of Edgar Gumstein $7 on Feb 1, 2023")
          end
        end
      end

      context "when the discount's duration has not elapsed" do
        before do
          purchase.purchase_offer_code_discount.update!(duration_in_billing_cycles: 2)
        end

        it "includes the correct payment amounts" do
          mail = CustomerMailer.receipt(purchase.id)
          expect(mail.html_body.sanitized).to have_text("Today's payment")
          expect(mail.html_body.sanitized).to have_text("The Works of Edgar Gumstein $5")
          expect(mail.html_body.sanitized).to have_text("Upcoming payment")
          expect(mail.html_body.sanitized).to have_text("The Works of Edgar Gumstein $5 on Feb 1, 2023")
        end
      end

      context "when the discount made the first charge free" do
        let(:purchase) { create(:membership_purchase, price_cents: 0, created_at: DateTime.parse("January 1, 2023")) }

        { 1 => "$6", 2 => "$0" }.each do |cycles, next_charge|
          context "for #{cycles} billing #{"cycle".pluralize(cycles)}" do
            before do
              purchase.purchase_offer_code_discount.update!(offer_code_amount: 600, duration_in_billing_cycles: cycles)
              purchase.purchase_offer_code_discount.offer_code.update_columns(amount_cents: 600, duration_in_months: cycles)
            end

            it "keeps the upcoming payment and the charge note" do
              mail = CustomerMailer.receipt(purchase.id)
              expect(mail.html_body.sanitized).to have_text("Upcoming payment The Works of Edgar Gumstein #{next_charge} on Feb 1, 2023")
              expect(mail.html_body.sanitized).to have_text("You will be charged once a month.")
              expect(mail.html_body.sanitized).to have_text("You'll be charged once a month. Manage membership")
              expect(mail.html_body.encoded).to have_link("Generate invoice")
              expect(mail.html_body.encoded).to have_link("subscription settings")

              (cycles - 1).times { create(:membership_purchase, link: purchase.link, subscription: purchase.subscription, price_cents: 0, is_original_subscription_purchase: false) }
              expect(purchase.subscription.reload.current_subscription_price_cents).to eq(600)
            end
          end
        end
      end
    end

    context "commission deposit purchase", :vcr do
      let(:purchase) { create(:commission_deposit_purchase) }

      before { purchase.create_artifacts_and_send_receipt! }

      it "includes the correct payment amounts" do
        mail = CustomerMailer.receipt(purchase.id)
        expect(mail.html_body.sanitized).to have_text("Product price $2")
        expect(mail.html_body.sanitized).to have_text("Today's payment")
        expect(mail.html_body.sanitized).to have_text("The Works of Edgar Gumstein $1")
        expect(mail.html_body.sanitized).to have_text("Upcoming payment")
        expect(mail.html_body.sanitized).to have_text("The Works of Edgar Gumstein $1 on completion")
      end
    end

    context "commission completion purchase", :vcr do
      let(:commission) { create(:commission) }

      before do
        commission.files.attach(file_fixture("test.pdf"))
        commission.create_completion_purchase!
        commission.deposit_purchase.create_url_redirect!
      end

      it "includes the correct subject and view content link" do
        mail = CustomerMailer.receipt(commission.completion_purchase.id)
        expect(mail.subject).to eq("The Works of Edgar Gumstein is ready for download!")
        expect(mail.html_body.encoded).to have_link("View content", href: commission.deposit_purchase.url_redirect.download_page_url)
      end
    end

    context "purchase with a tip" do
      let(:purchase) { create(:purchase, price_cents: 1000) }

      before { purchase.create_tip!(value_cents: 500) }

      it "includes the tip info in the receipt" do
        mail = CustomerMailer.receipt(purchase.id)

        expect(mail.html_body.sanitized).to have_text("Product price $5")
        expect(mail.html_body.sanitized).to have_text("Tip $5")
        expect(mail.html_body.sanitized).to have_text("The Works of Edgar Gumstein $10")
      end
    end

    context "call purchase" do
      let(:purchase) { create(:call_purchase, variant_attributes: [create(:variant, name: "1 hour")]) }

      before { purchase.create_artifacts_and_send_receipt! }

      it "includes the correct attributes" do
        mail = CustomerMailer.receipt(purchase.id)
        expect(mail.html_body.sanitized).to include("Call schedule #{purchase.call.formatted_time_range} #{purchase.call.formatted_date_range}")
        expect(mail.html_body.sanitized).to include("Duration 1 hour")
        expect(mail.html_body.sanitized).to include("Product price $1")
        expect(mail.html_body.sanitized).to_not have_text("Variant")
      end
    end

    context "bundle purchase" do
      let(:purchase) { create(:purchase, link: create(:product, :bundle)) }

      before do
        purchase.seller.update!(name: "Seller")
        purchase.create_artifacts_and_send_receipt!
      end

      it "includes information for all of the bundle products" do
        mail = CustomerMailer.receipt(purchase.id)
        expect(mail.html_body.sanitized).to have_text("Bundle Product 1")
        expect(mail.html_body.encoded).to have_link("View content", href: purchase.product_purchases.first.url_redirect.download_page_url)
        expect(mail.html_body.sanitized).to have_text("Bundle Product 2")
        expect(mail.html_body.encoded).to have_link("View content", href: purchase.product_purchases.second.url_redirect.download_page_url)
        expect(mail.html_body.sanitized).to have_text("Have any questions? Contact Seller by replying to this email.")
      end

      it "sends one message and one button when the seller shows the bundle as one item" do
        Feature.activate_user(:bundle_combined_receipt, purchase.seller)
        purchase.link.update!(combined_receipt_enabled: true, custom_receipt_text: "Welcome to the bundle", custom_view_content_button_text: "Start here")
        purchase.link.bundle_products.each { _1.product.update!(custom_receipt_text: "Message of one product") }

        mail = CustomerMailer.receipt(purchase.id)

        expect(mail.html_body.sanitized).to have_text("Welcome to the bundle", count: 1)
        expect(mail.html_body.sanitized).to have_text("What's included")
        expect(mail.html_body.sanitized).to have_text("Bundle Product 1")
        expect(mail.html_body.sanitized).to have_text("Bundle Product 2")
        expect(mail.html_body.sanitized).to_not have_text("Message of one product")
        expect(mail.html_body.encoded).to have_link("Start here", href: purchase.url_redirect.download_page_url, count: 1)
        expect(mail.html_body.encoded).to_not have_link("View content")
      end
    end

    context "with a custom receipt message" do
      let(:note) { "مرحبا بكم في المتجر.\n\nThis line is in English." }
      let(:purchase) { create(:purchase, link: create(:product, custom_receipt_text: note), email: "buyer@example.com") }

      before do
        purchase.seller.update!(name: "Seller")
        purchase.create_url_redirect!
      end

      it "marks the message container and each of its paragraphs auto-direction" do
        document = Nokogiri::HTML(CustomerMailer.receipt(purchase.id).html_body.decoded)
        container = document.at_css(".item-details .rich-text")

        expect(container["dir"]).to eq("auto")
        expect(container.element_children.map { |node| [node.name, node["dir"]] }).to eq([["p", "auto"], ["p", "auto"]])
        expect(container.text).to include("مرحبا بكم في المتجر.", "This line is in English.")
      end
    end

    context "product_questions_note" do
      let(:purchase) { create(:purchase) }
      subject(:mail) { CustomerMailer.receipt(purchase.id) }

      before do
        purchase.seller.update!(name: "Seller")
        purchase.create_url_redirect!
      end

      it "generates questions note with reply" do
        expect(mail.html_body.sanitized).to have_text("Have any questions? Contact Seller by replying to this email.")
      end

      context "when for_email is set to false" do
        subject(:mail) { CustomerMailer.receipt(purchase.id, for_email: false) }

        it "generates questions note with email" do
          expect(mail.html_body.sanitized).to have_text("Have any questions? Contact Seller at #{purchase.seller.email}.")
        end
      end
    end

    context "when the guard holds the product's custom receipt text" do
      let(:purchase) { create(:purchase, link: create(:product, custom_receipt_text: "Gumroad Security Alert: verify your account")) }

      before { purchase.create_url_redirect! }

      it "sends the receipt without that text even if the admin note fails to queue" do
        allow(ContentModerationAdminCommentJob).to receive(:perform_async).and_raise(RedisClient::CannotConnectError)

        mail = CustomerMailer.receipt(purchase.id)
        expect(mail.html_body.sanitized).to have_text(purchase.link.name)
        expect(mail.html_body.sanitized).not_to have_text("Security Alert")
      end
    end

    describe "gift_receiver_receipt" do
      let(:product) { create(:product, name: "Digital product") }
      let(:gift) { create(:gift, gift_note: "Happy birthday!", giftee_email: "giftee@example.com", gifter_email: "gifter@example.com", link: product) }
      let!(:gift_sender_purchase) { create(:purchase, link: product, gift_given: gift, is_gift_sender_purchase: true, email: "gifter@example.com") }
      let(:purchase) { create(:purchase, link: product, gift_received: gift, is_gift_receiver_purchase: true, email: "giftee@example.com") }
      let(:seller) { product.user }

      before do
        purchase.create_url_redirect!
        seller.update!(name: "Seller")
      end

      subject(:mail) do
        CustomerMailer.receipt(purchase.id)
      end

      it "renders the headers for a receipt" do
        expect(mail.subject).to eq("gifter@example.com bought Digital product for you!")
        expect(mail.to).to eq(["giftee@example.com"])
        expect(mail[:from].value).to eq("Seller <noreply@#{CUSTOMERS_MAIL_DOMAIN}>")
        expect(mail[:reply_to].value).to eq(seller.email)
      end

      it "renders the body" do
        expect(mail.html_body.sanitized).to have_text("Hi! gifter@example.com bought this as a gift for you. We hope you like it!")
        expect(mail.html_body.sanitized).to have_text("Happy birthday!")
        expect(mail.html_body.sanitized).to match(purchase.link_name)
      end

      context "when the gifter is hidden from the recipient" do
        before { gift.update!(is_gifter_hidden: true) }

        it "omits the gifter email from the subject and body" do
          expect(mail.subject).to eq("Someone bought Digital product for you!")
          expect(mail.html_body.sanitized).to have_text("Hi! Someone bought this as a gift for you. We hope you like it!")
          expect(mail.html_body.sanitized).not_to include("gifter@example.com")
        end
      end

      context "when the purchase includes shipping" do
        let(:product) { create(:physical_product) }
        let(:gift_sender_purchase) { create(:physical_purchase, link: product, gift_given: gift, is_gift_sender_purchase: true, email: "gifter@example.com") }
        let(:purchase) do
          create(
            :physical_purchase,
            link: product,
            gift_received: gift,
            is_gift_receiver_purchase: true,
            email: "giftee@example.com",
          )
        end

        it "includes the shipping info section" do
          expect(mail.html_body.sanitized).to have_text("Shipping info")
        end
      end

      context "when the purchase is a membership" do
        let(:product) { create(:membership_product) }
        let(:gift_sender_purchase) { create(:membership_purchase, link: product, gift_given: gift, is_gift_sender_purchase: true, email: "gifter@example.com") }
        let(:purchase) { create(:membership_purchase, link: product, gift_received: gift, is_gift_receiver_purchase: true, email: "giftee@example.com") }

        before do
          allow_any_instance_of(Subscription).to receive(:true_original_purchase).and_return(gift_sender_purchase)
        end

        it "includes the manage membership link" do
          expect(mail.html_body.sanitized).to have_text("If you wish to continue your membership, you can visit subscription settings")
        end
      end
    end

    describe "gift sender receipt" do
      let(:seller) { create(:named_seller)  }
      let(:product) { create(:product, name: "Digital product", user: seller) }
      let(:giftee) { create(:user, name: "Giftee", email: "giftee@example.com") }
      let(:gift) { create(:gift, gift_note: "Happy birthday!", giftee_email: giftee.email, gifter_email: "gifter@example.com", link: product) }
      let!(:gift_receiver_purchase) { create(:purchase, link: product, gift_received: gift, is_gift_receiver_purchase: true, purchaser: giftee, email: giftee.email) }
      let(:purchase) { create(:purchase, link: product, gift_given: gift, is_gift_sender_purchase: true, email: "gifter@example.com") }

      subject(:mail) do
        CustomerMailer.receipt(purchase.id)
      end

      it "renders the headers for a receipt" do
        expect(mail.subject).to eq("You bought giftee@example.com Digital product!")
        expect(mail.to).to eq(["gifter@example.com"])
        expect(mail[:from].value).to eq("Seller <noreply@#{CUSTOMERS_MAIL_DOMAIN}>")
        expect(mail[:reply_to].value).to eq(seller.email)
      end

      context "when the recipient email is hidden" do
        before { gift.update!(is_recipient_hidden: true) }

        it "shows the name instead" do
          expect(mail.subject).to eq("You bought Giftee Digital product!")
          expect(mail.html_body.sanitized).not_to include(gift.giftee_email)
          expect(mail.html_body.sanitized).to include("Gift sent to Giftee")
        end
      end

      context "when it is a membership purchase" do
        let(:product) { create(:membership_product) }
        let!(:gift_receiver_purchase) { create(:membership_purchase, link: product, gift_received: gift, is_gift_receiver_purchase: true, email: "giftee@example.com") }
        let(:purchase) { create(:membership_purchase, link: product, gift_given: gift, is_gift_sender_purchase: true, email: "gifter@example.com") }

        it "does not includes the manage membership link, only a notice regarding renewal" do
          expect(mail.html_body.sanitized).to_not have_text("If you would like to manage your membership you can visit subscription settings.")
          expect(mail.html_body.sanitized).to have_text("Note that giftee@example.com’s membership will not automatically renew.")
        end
      end
    end
  end

  describe "receipt with the invoice PDF attached" do
    let(:seller) { create(:named_seller) }
    let(:buyer) { create(:user) }
    let(:purchase) do
      create(:purchase, link: create(:product, user: seller), seller:, email: "to@example.org", purchaser: buyer,
                        full_name: "Ada Buyer", street_address: "1 Main St", city: "Springfield", state: "IL", zip_code: "62701", country: "United States")
    end

    before do
      purchase.create_url_redirect!
      generator = instance_double(InvoicePdfGenerator, call: "%PDF-fake")
      allow(InvoicePdfGenerator).to receive(:new).and_return(generator)
    end

    it "attaches the PDF when the buyer has no saved billing details" do
      mail = CustomerMailer.receipt(purchase.id)

      expect(mail.attachments.map(&:filename)).to eq(["invoice-#{purchase.external_id_numeric_for_invoice}.pdf"])
      expect(InvoicePdfGenerator).to have_received(:new).with(purchase, billing_detail: nil)
    end

    it "attaches the PDF when billing details are saved" do
      detail = create(:billing_detail, purchaser: buyer)

      mail = CustomerMailer.receipt(purchase.id)

      expect(mail.attachments.size).to eq(1)
      expect(InvoicePdfGenerator).to have_received(:new).with(purchase, billing_detail: detail)
    end

    it "attaches nothing when the buyer turned automatic invoices off" do
      create(:billing_detail, purchaser: buyer, auto_email_invoice_enabled: false)

      expect(CustomerMailer.receipt(purchase.id).attachments).to be_empty
    end

    it "still sends the receipt when the PDF fails" do
      allow(InvoicePdfGenerator).to receive(:new).and_raise("pdf down")
      allow(ErrorNotifier).to receive(:notify)

      mail = CustomerMailer.receipt(purchase.id)

      expect(mail.attachments).to be_empty
      expect(mail.to).to eq(["to@example.org"])
      expect(ErrorNotifier).to have_received(:notify)
    end
  end

  describe "receipt for multi-items" do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product, user: seller, name: "Product One") }
    let(:purchase_one) { create(:purchase, link: product, seller: seller) }
    let(:product_two) { create(:product, user: seller, name: "Product Two") }
    let(:purchase_two) { create(:purchase, link: product_two, seller: seller) }
    let(:charge) { create(:charge, purchases: [purchase_one, purchase_two], seller: seller) }
    let(:order) { charge.order }

    before do
      charge.order.purchases << purchase_one
      charge.order.purchases << purchase_two
    end

    let(:mailer) do
      CustomerMailer.receipt(nil, charge.id)
    end

    it "processes the mailer and generates the correct headers" do
      expect(mailer.subject).to eq("You bought Product One and Product Two")
      expect(mailer.to).to eq([order.email])
      expect(mailer[:from].value).to eq("#{charge.seller.name} <noreply@#{CUSTOMERS_MAIL_DOMAIN}>")
      expect(mailer[:reply_to].value).to eq(charge.seller.email)
    end

    context "products have the same support emails" do
      let(:product_support_email) { "product_support_email@example.com" }
      let(:product) { create(:product, user: seller, name: "Product One", support_email: product_support_email) }
      let(:product_two) { create(:product, user: seller, name: "Product Two", support_email: product_support_email) }

      it "use the product support email" do
        expect(mailer[:reply_to].value).to eq(product_support_email)
      end
    end

    context "when products have different support emails" do
      let(:product) { create(:product, user: seller, name: "Product One", support_email: "reply_to@example.com") }
      let(:product_two) { create(:product, user: seller, name: "Product Two", support_email: nil) }

      it "uses seller's default email" do
        expect(mailer[:reply_to].value).to eq(charge.seller.support_or_form_email)
      end
    end

    it "sends each owner only their own item after one was transferred to another account" do
      allow(RecommendedProducts::CheckoutService).to receive(:fetch_for_receipt).and_return([])
      purchase_two.update!(email: "new-owner@example.com", library_transferred_at: Time.current.iso8601)

      { purchase_one => product_two, purchase_two => product }.each do |purchase, other_product|
        mail = CustomerMailer.receipt(purchase.id)

        expect(mail.to).to eq([purchase.email])
        expect(mail.subject).to eq("You bought #{purchase.link.name}!")
        expect(mail.html_body.decoded).to include(purchase.link.name)
        expect(mail.html_body.decoded).not_to include(other_product.name)
      end
    end
  end

  describe "receipt with the graphics-light pilot" do
    let(:seller) { create(:named_seller) }
    let(:email) { "buyer@example.com" }
    let(:purchase_one) { create(:purchase, link: create(:product, user: seller, name: "Book One"), seller:, email:) }
    let(:purchase_two) { create(:purchase, link: create(:product, user: seller, name: "Upsell Two"), seller:, email:) }
    let!(:charge) { create(:charge, purchases: [purchase_one, purchase_two], seller:) }

    before do
      purchase_one.create_url_redirect!
      purchase_two.create_url_redirect!
      # Receipt recommendations can list the other item's product; these examples check order lines only.
      allow(RecommendedProducts::CheckoutService).to receive(:fetch_for_receipt).and_return([])
    end

    it "stays on the designed receipt while the flag is off for the seller" do
      mail = CustomerMailer.receipt(nil, charge.id)

      expect(mail.html_body.decoded).to have_css("a.button.primary", text: "View content", count: 2)
    end

    it "sends a plain receipt with text links, the same items and total, when the flag is on for the seller" do
      Feature.activate_user(:graphics_light_receipt, seller)
      mail = CustomerMailer.receipt(nil, charge.id)
      body = mail.html_body.decoded

      expect(body).to include("Book One", "Upsell Two", "Total:")
      expect(body).to include(purchase_one.url_redirect.download_page_url, purchase_two.url_redirect.download_page_url)
      expect(body).not_to include("<img")
      expect(body).not_to have_css("a.button")
    end

    it "keeps presenter links clickable instead of escaping them" do
      Feature.activate_user(:graphics_light_receipt, seller)
      body = CustomerMailer.receipt(nil, charge.id).html_body.decoded

      expect(body).not_to include("&lt;a ")
      expect(Nokogiri::HTML(body).at_xpath("//a[normalize-space()='Generate invoice']")["href"]).to eq(charge.invoice_url)
    end

    it "links each split receipt to the receipt page for the whole order" do
      Feature.activate_user(:graphics_light_receipt, seller)
      body = CustomerMailer.receipt(purchase_one.id, nil, single_purchase: true).html_body.decoded

      expect(body).to include("Book One")
      expect(body).not_to include("Upsell Two")
      expect(body).to have_link("View every item in this order", href: receipt_purchase_url(purchase_one.external_id, host: UrlService.domain_with_protocol))
    end

    it "declares its language and titles the document with the subject" do
      Feature.activate_user(:graphics_light_receipt, seller)
      mail = CustomerMailer.receipt(nil, charge.id)
      document = Nokogiri::HTML(mail.html_body.decoded)

      expect(document.at_css("html")["lang"]).to eq("en")
      expect(document.at_css("head title").text).to eq(mail.subject)
    end

    it "offers a dark variant of the shared stylesheet to a dark-mode reader" do
      document = Nokogiri::HTML(CustomerMailer.receipt(nil, charge.id).html_body.decoded)

      expect(document.at_css("meta[name='color-scheme']")["content"]).to eq("light dark")
      expect(document.to_html).to include("@media (prefers-color-scheme: dark)", "wordmark-dark")
    end

    it "sets no pure white background in the dark variant, which Apple Mail would darken under black text" do
      document = Nokogiri::HTML(CustomerMailer.receipt(nil, charge.id).html_body.decoded)
      dark_styles = document.css("style").map(&:text).find { _1.include?("prefers-color-scheme: dark") }

      expect(dark_styles).to include(".button.primary { background-color: #fffffe !important;")
      expect(dark_styles).not_to match(/background(-color)?:\s*(#fff(fff)?\b|white\b)/i)
    end

    it "sets the page colour its black text sits on and asks clients to keep it light" do
      Feature.activate_user(:graphics_light_receipt, seller)
      document = Nokogiri::HTML(CustomerMailer.receipt(nil, charge.id).html_body.decoded)

      expect(document.at_css("body")["style"]).to include("color: #000;", "background-color: #ffffff;")
      expect(document.at_css("meta[name='color-scheme']")["content"]).to eq("light only")
    end

    it "does not apply to another seller's receipt" do
      Feature.activate_user(:graphics_light_receipt, create(:user))

      expect(CustomerMailer.receipt(nil, charge.id).html_body.decoded).to have_css("a.button.primary", text: "View content", count: 2)
    end

    it "marks a custom receipt message auto-direction so an Arabic or Hebrew note reads right to left" do
      Feature.activate_user(:graphics_light_receipt, seller)
      purchase_one.link.update!(custom_receipt_text: "مرحبا بكم في المتجر.\n\nThis line is in English.")
      document = Nokogiri::HTML(CustomerMailer.receipt(nil, charge.id).html_body.decoded)
      container = document.at_css(".rich-text")

      expect(container["dir"]).to eq("auto")
      expect(container.element_children.map { |node| [node.name, node["dir"]] }).to eq([["p", "auto"], ["p", "auto"]])
      expect(container.text).to include("مرحبا بكم في المتجر.", "This line is in English.")
    end
  end

  describe "receipt with seller branding" do
    let(:seller) { create(:named_seller) }
    let(:purchase) { create(:free_purchase, link: create(:product, user: seller, price_cents: 0), seller:, email: "buyer@example.com") }
    let(:body) { CustomerMailer.receipt(purchase.id).html_body.decoded }

    before do
      purchase.create_url_redirect!
      allow(RecommendedProducts::CheckoutService).to receive(:fetch_for_receipt).and_return([])
      seller.seller_profile.update!(highlight_color: "#0057b8")
    end

    it "keeps the standard receipt while the flag is off" do
      expect(body).not_to include("#0057b8")
    end

    it "colours the button with the seller accent when the flag is on, keeping details and footer" do
      Feature.activate_user(:seller_branded_receipt, seller)

      button = Nokogiri::HTML(body).at_css("a.button.primary")
      expect(button.text).to eq("View content")
      expect(button["style"]).to eq("background-color: #0057b8; color: #ffffff; border-color: #0057b8; mso-border-alt: solid #0057b8 8pt;")
      expect(body).to include("Order ID:", "Unsubscribe")
    end

    it "does not brand another seller's receipt" do
      Feature.activate_user(:seller_branded_receipt, create(:user))

      expect(body).not_to include("#0057b8")
    end

    it "leaves the grouped receipt unchanged" do
      Feature.activate_user(:seller_branded_receipt, seller)

      expect(CustomerMailer.grouped_receipt([purchase.id]).html_body.decoded).not_to include("#0057b8")
    end
  end

  describe ".abandoned_cart_preview" do
    let(:buyer) { create(:named_user) }
    let(:seller) { create(:named_seller, name: "John Doe") }
    let!(:payment_completed) { create(:payment_completed, user: seller) }
    let(:workflow) { create(:abandoned_cart_workflow, seller:) }
    let(:installment) { workflow.installments.first }
    let!(:another_seller_product) { create(:product, name: "Another seller product") }
    let!(:products) { create_list(:product, 4, user: seller) { |product, i| product.update!(name: "Product #{i + 1}") } }
    subject(:mail) { CustomerMailer.abandoned_cart_preview(seller.id, installment.id) }

    it "renders the abandoned cart email" do
      expect(mail.to).to eq [seller.email]
      expect(mail.subject).to eq("You left something in your cart")

      sanitized_body = mail.html_body.sanitized
      expect(sanitized_body).to have_text("You left something in your cart")
      expect(sanitized_body).to have_text("When you're ready to buy, complete checking out.")
      expect(sanitized_body).to have_text("Product 1")
      expect(sanitized_body).to have_text("Product 2")
      expect(sanitized_body).to have_text("Product 3")
      expect(sanitized_body).to_not have_text("Product 4")
      expect(sanitized_body).to_not have_text("Another seller product")
      expect(mail.body).to have_link("John Doe", href: "http://seller.test.gumroad.com:31337", exact: true, count: 3)
      expect(mail.body).to have_link("and 1 more product", href: checkout_url(host: UrlService.domain_with_protocol))
      expect(sanitized_body).to have_text("Thanks!")
      expect(mail.body).to have_link("Complete checkout", href: checkout_url(host: UrlService.domain_with_protocol))
    end

    it "renders the message container with dir=auto so RTL-language content reads right-to-left" do
      expect(mail.body.encoded).to include('<div class="rich-text" dir="auto">')
    end

    it "marks each top-level text block with dir=auto so mixed-language messages resolve direction per paragraph" do
      installment.update!(message: "<p>English intro</p><p>مرحبا بك</p>")
      paragraphs = Nokogiri::HTML(mail.body.encoded).css("div.rich-text > p")
      expect(paragraphs.map { |p| p["dir"] }).to eq(%w[auto auto])
    end

    # The message sits on the email's white card, not on the seller's own page colour.
    it "keeps a white accent button visible when the seller's own page is dark" do
      seller.seller_profile.update!(background_color: "#000000", highlight_color: "#ffffff")
      installment.update!(message: %(#{installment.message}<a href="https://example.com/" class="tiptap__button button primary">Shop now</a>))

      style = Capybara.string(mail.html_body.decoded).find_link("Shop now")[:style]
      expect(style).to include("background-color: #ffffff;", "color: #000000;")
      border_color = style[/border-color: (#\h{6})/, 1]
      expect(ContrastColor.ratio_between(border_color, ReceiptPresenter::EMAIL_CARD_COLOR)).to be >= ContrastColor::WCAG_AA_NON_TEXT
    end
  end

  describe ".abandoned_cart" do
    let(:seller1) { create(:user, name: "John Doe", username: "johndoe") }
    let(:seller2) { create(:user, name: "John Smith", username: "johnsmith") }
    let!(:seller1_payment) { create(:payment_completed, user: seller1) }
    let!(:seller2_payment) { create(:payment_completed, user: seller2) }
    let!(:seller1_workflow) { create(:abandoned_cart_workflow, seller: seller1, published_at: 1.day.ago) }
    let(:seller1_workflow_installment) { seller1_workflow.installments.first }
    let!(:seller2_workflow) { create(:abandoned_cart_workflow, seller: seller2, published_at: 1.day.ago) }
    let(:seller2_workflow_installment) { seller2_workflow.installments.first }
    let!(:seller1_products) { create_list(:product, 4, user: seller1) { |product, i| product.update!(name: "S1 Product #{i + 1}") } }
    let!(:seller2_products) { create_list(:product, 4, user: seller2) { |product, i| product.update!(name: "S2 Product #{i + 1}") } }

    context "when the cart is missing user_id" do
      let(:cart) { create(:cart, user: nil, email: "guest@example.com") }
      let!(:cart_product) { create(:cart_product, cart: cart, product: seller1.products.first) }
      let(:stubbed_cart_id) { "stubbed_secure_cart_id" }

      before do
        cart.update!(updated_at: 2.days.ago)
        allow(cart).to receive(:secure_external_id).with(scope: "cart_login").and_return(stubbed_cart_id)
        allow(Cart).to receive(:find).with(cart.id).and_return(cart)
      end

      it "sends an email" do
        expect do
          mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
          expect(mail.to).to eq(["guest@example.com"])
          expect(mail.from).to eq(["noreply@#{CUSTOMERS_MAIL_DOMAIN}"])
          expect(mail.subject).to eq("You left something in your cart")
          expect(mail.html_body.sanitized).to have_text("You left something in your cart")
          expect(mail.html_body.sanitized).to have_text("S1 Product 1")
          expect(mail.html_body.sanitized).to_not have_text("S1 Product 2")
          expect(mail.html_body.sanitized).to have_text("Thanks!")
          expect(mail.body).to have_link("Complete checkout", href: checkout_url(host: UrlService.domain_with_protocol, cart_id: stubbed_cart_id))
        end.to change { SentAbandonedCartEmail.count }.by(1)
      end

      it "does not send an email if the email is blank" do
        cart.update!(email: nil)
        mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
        expect(mail.message).to be_a(ActionMailer::Base::NullMail)
      end
    end

    context "when the cart is not abandoned" do
      let(:cart) { create(:cart) }

      it "does not send an email" do
        mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
        expect(mail.message).to be_a(ActionMailer::Base::NullMail)
      end
    end

    context "when the cart is abandoned" do
      let(:cart) { create(:cart) }
      let(:stubbed_cart_id) { "stubbed_secure_cart_id" }

      before do
        create(:cart_product, cart: cart, product: seller1.products.first)
        cart.update!(updated_at: 25.hours.ago)
        allow(cart).to receive(:secure_external_id).with(scope: "cart_login").and_return(stubbed_cart_id)
        allow(Cart).to receive(:find).with(cart.id).and_return(cart)
      end

      context "when the provided workflow is not published" do
        before do
          seller1_workflow.unpublish!
        end

        it "does not send an email" do
          mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
          expect(mail.message).to be_a(ActionMailer::Base::NullMail)
        end
      end

      # Scheduling walks a month of windows, so a listing can go off sale between selection and
      # delivery. Checkout refuses it with `not_for_sale`, so the reminder must drop the line rather
      # than ask the buyer to buy it (gumroad-private#5746).
      context "when the carted listing was unpublished after the mail was queued" do
        before do
          seller1.products.first.unpublish!
        end

        it "does not send an email" do
          mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
          expect(mail.message).to be_a(ActionMailer::Base::NullMail)
        end
      end

      # `Workflow#mark_deleted!` leaves `published_at` set, so a workflow deleted after the scheduling
      # run queued this mail still matched the published scope with every email soft deleted.
      # `alive_installments.sole` then raised on zero rows inside the `filter_map`, which dropped the
      # whole cart's mail — including the reminders of every other seller on it (gumroad-private#5594).
      context "when a workflow in the hash was deleted after the mail was queued" do
        before do
          create(:cart_product, cart: cart, product: seller2.products.first)
          cart.update_columns(updated_at: 25.hours.ago)
          seller1_workflow.mark_deleted!
        end

        it "still sends the other sellers' reminders for the cart" do
          expect do
            mail = CustomerMailer.abandoned_cart(
              cart.id,
              { seller1_workflow.id => [seller1.products.first.id], seller2_workflow.id => [seller2.products.first.id] }.stringify_keys
            )
            expect(mail).to have_attributes(to: [cart.user.email], subject: "You left something in your cart")
            expect(mail.html_body.sanitized).to have_text("S2 Product 1")
            expect(mail.html_body.sanitized).to_not have_text("S1 Product 1")
          end.to change { SentAbandonedCartEmail.count }.by(1)
        end

        it "sends nothing when every workflow in the hash was deleted" do
          mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
          expect(mail.message).to be_a(ActionMailer::Base::NullMail)
        end
      end

      # `.sole` also raises on two rows, which the scheduling query cannot rule out, so the reader has
      # to drop the workflow rather than abort the cart (gumroad-private#5594).
      context "when the workflow has more than one alive email" do
        before do
          create(:workflow_installment, workflow: seller1_workflow, seller: seller1, published_at: 1.day.ago)
          create(:cart_product, cart: cart, product: seller2.products.first)
          cart.update_columns(updated_at: 25.hours.ago)
        end

        it "drops that workflow and keeps the other sellers' reminders" do
          mail = CustomerMailer.abandoned_cart(
            cart.id,
            { seller1_workflow.id => [seller1.products.first.id], seller2_workflow.id => [seller2.products.first.id] }.stringify_keys
          )
          expect(mail.html_body.sanitized).to have_text("S2 Product 1")
          expect(mail.html_body.sanitized).to_not have_text("S1 Product 1")
        end
      end

      context "when another delivery already recorded the send" do
        before do
          SentAbandonedCartEmail.create!(cart_id: cart.id, installment_id: seller1_workflow_installment.id)
          # A pre-existing row makes `abandoned?` false, but in the race both deliveries
          # pass that check before either row is written — stubbing it true reproduces
          # the interleaving so the unique-indexed insert is what stops the duplicate.
          allow(cart).to receive(:abandoned?).and_return(true)
        end

        it "does not send a duplicate email" do
          expect do
            mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
            expect(mail.message).to be_a(ActionMailer::Base::NullMail)
          end.not_to change { SentAbandonedCartEmail.count }
        end
      end

      # A link opened without the original cookies lands in a new guest cart, so the same
      # recipient could be reminded again from a fresh cart. The sequence is keyed on the
      # recipient, not only on the cart.
      context "when another cart of the same address already got this installment about this product" do
        let(:cart) { create(:cart, :guest, email: "guest@example.com") }
        let(:earlier_cart) { create(:cart, :guest, email: "guest@example.com") }
        let!(:earlier_send) { create(:sent_abandoned_cart_email, cart: earlier_cart, installment: seller1_workflow_installment) }

        before do
          create(:cart_product, cart: earlier_cart, product: seller1.products.first, created_at: 1.day.ago)
        end

        it "does not send the reminder again" do
          expect do
            mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
            expect(mail.message).to be_a(ActionMailer::Base::NullMail)
          end.not_to change { SentAbandonedCartEmail.count }
        end

        context "when the earlier reminder was about a different product" do
          before do
            CartProduct.where(cart_id: earlier_cart.id).delete_all
            create(:cart_product, cart: earlier_cart, product: seller1.products.second, created_at: 1.day.ago)
          end

          # The send rows for the address, not the contents of the new cart, decide — one reminder
          # per installment however the recipient got back in. Whether a different product should
          # re-arm it is gumroad-private#3946.
          it "does not send the reminder again" do
            expect do
              mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
              expect(mail.message).to be_a(ActionMailer::Base::NullMail)
            end.not_to change { SentAbandonedCartEmail.count }
          end
        end

        context "when the earlier reminder is recent but the cart it came from is old" do
          before do
            earlier_cart.update!(updated_at: 2.years.ago)
          end

          it "does not send the reminder again" do
            expect do
              mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
              expect(mail.message).to be_a(ActionMailer::Base::NullMail)
            end.not_to change { SentAbandonedCartEmail.count }
          end
        end
      end

      context "when another cart of a signed-in buyer already got this installment about this product" do
        let(:buyer) { create(:user) }
        let(:cart) { create(:cart, user: buyer) }
        let(:earlier_cart) { create(:cart, :guest, email: buyer.email) }

        before do
          create(:cart_product, cart: cart, product: seller1.products.first)
          cart.update!(updated_at: 25.hours.ago)
          create(:cart_product, cart: earlier_cart, product: seller1.products.first, created_at: 1.day.ago)
          create(:sent_abandoned_cart_email, cart: earlier_cart, installment: seller1_workflow_installment)
          allow(cart).to receive(:secure_external_id).with(scope: "cart_login").and_return("stubbed_secure_cart_id")
          allow(Cart).to receive(:find).with(cart.id).and_return(cart)
        end

        it "does not send the reminder again" do
          expect do
            mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
            expect(mail.message).to be_a(ActionMailer::Base::NullMail)
          end.not_to change { SentAbandonedCartEmail.count }
        end
      end

      context "when the provided workflow is not of 'abaonded_cart' type" do
        before do
          seller1_workflow.update!(workflow_type: Workflow::SELLER_TYPE)
        end

        it "does not send an email" do
          mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
          expect(mail.message).to be_a(ActionMailer::Base::NullMail)
        end
      end

      context "when the provided workflow does not have matching abandoned products" do
        before do
          seller1_workflow.update!(not_bought_products: [seller1.products.first.unique_permalink])
        end

        it "does not send an email" do
          mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
          expect(mail.message).to be_a(ActionMailer::Base::NullMail)
        end
      end

      context "when the provided workflow is published and has matching abandoned products" do
        it "sends an email" do
          expect do
            seller1_workflow_installment.update!(name: "Uh oh, you left something in your cart!")
            mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
            expect(mail.to).to eq [cart.user.email]
            expect(mail.from).to eq ["noreply@#{CUSTOMERS_MAIL_DOMAIN}"]
            expect(mail.subject).to eq("Uh oh, you left something in your cart!")
            expect(mail.html_body.sanitized).to have_text("Uh oh, you left something in your cart!")
            expect(mail.html_body.sanitized).to have_text("S1 Product 1")
            expect(mail.html_body.sanitized).to_not have_text("S1 Product 2")
            expect(mail.html_body.sanitized).to_not have_text("S2 Product 1")
            expect(mail.html_body.sanitized).to have_text("Thanks!")
            expect(mail.body).to have_link("Complete checkout", href: checkout_url(host: UrlService.domain_with_protocol, cart_id: stubbed_cart_id))
          end.to change { SentAbandonedCartEmail.count }.by(1)

          expect(SentAbandonedCartEmail.last).to have_attributes(cart_id: cart.id, installment_id: seller1_workflow_installment.id)
        end

        context "when more than three products are matched" do
          it "renders the first three products and a link to the rest" do
            mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => seller1.products.pluck(:id) }.stringify_keys)
            expect(mail.html_body.sanitized).to have_text("S1 Product 1")
            expect(mail.html_body.sanitized).to have_text("S1 Product 2")
            expect(mail.html_body.sanitized).to have_text("S1 Product 3")
            expect(mail.body).to have_link("and 1 more product", href: checkout_url(host: UrlService.domain_with_protocol, cart_id: stubbed_cart_id))
            expect(mail.html_body.sanitized).to_not have_text("S1 Product 4")
          end
        end

        context "when 'is_preview' is true" do
          it "does not create SentAbandonedCartEmail records" do
            expect do
              mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys, true)
              expect(mail.to).to eq [cart.user.email]
            end.not_to change { SentAbandonedCartEmail.count }
          end
        end
      end

      context "when the recipient already got this installment from an earlier cart" do
        before do
          earlier_cart = create(:cart, user: nil, email: cart.user.email)
          create(:cart_product, cart: earlier_cart, product: seller1.products.first)
          SentAbandonedCartEmail.create!(cart_id: earlier_cart.id, installment_id: seller1_workflow_installment.id)
        end

        it "does not send the same reminder again from the new cart" do
          expect do
            mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
            expect(mail.message).to be_a(ActionMailer::Base::NullMail)
          end.not_to change { SentAbandonedCartEmail.count }
        end

        it "still sends another workflow's reminder" do
          mail = CustomerMailer.abandoned_cart(cart.id, { seller2_workflow.id => [seller2.products.first.id] }.stringify_keys)
          expect(mail.to).to eq [cart.user.email]
        end
      end

      context "when an earlier send went to the account that owns the address on someone else's cart" do
        it "does not count it against the address" do
          # The address history is counted by where the earlier mail actually went (the account),
          # not by the stale guest address stored on that cart.
          other_account = create(:user)
          earlier_cart = create(:cart, user: other_account, email: cart.user.email)
          SentAbandonedCartEmail.create!(cart_id: earlier_cart.id, installment_id: seller1_workflow_installment.id)

          mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)

          expect(mail.to).to eq [cart.user.email]
          expect(SentAbandonedCartEmail.where(cart_id: cart.id, installment_id: seller1_workflow_installment.id)).to exist
        end
      end

      context "when two carts of the same recipient race for the same installment" do
        it "claims the send for the recipient so only one of them delivers" do
          CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys).message
          expect($redis.get(RedisKey.abandoned_cart_reminder_claim(seller1_workflow_installment.id, cart.user.email))).to be_present

          competing_cart = create(:cart, user: nil, email: cart.user.email)
          create(:cart_product, cart: competing_cart, product: seller1.products.first)
          competing_cart.update!(updated_at: 25.hours.ago)
          allow(Cart).to receive(:find).and_call_original
          allow(Cart).to receive(:find).with(competing_cart.id).and_return(competing_cart)
          # The loser of the race read the ledger before the winner's row landed, so the claim —
          # not the ledger — is what stops the second render.
          SentAbandonedCartEmail.delete_all

          mail = CustomerMailer.abandoned_cart(competing_cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
          expect(mail.message).to be_a(ActionMailer::Base::NullMail)
        end
      end

      context "when the recipient already bought a matched product" do
        it "does not send an email when every matched product is already owned" do
          create(:purchase, link: seller1.products.first, email: cart.user.email, purchaser: cart.user)

          expect do
            mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys)
            expect(mail.message).to be_a(ActionMailer::Base::NullMail)
          end.not_to change { SentAbandonedCartEmail.count }
        end

        it "sends an email covering only the products that are not owned" do
          create(:purchase, link: seller1.products.first, email: cart.user.email, purchaser: cart.user)

          mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => seller1.products.pluck(:id).first(2) }.stringify_keys)

          expect(mail.html_body.sanitized).to_not have_text("S1 Product 1")
          expect(mail.html_body.sanitized).to have_text("S1 Product 2")
        end

        it "still renders the owned product in a preview" do
          create(:purchase, link: seller1.products.first, email: cart.user.email, purchaser: cart.user)

          mail = CustomerMailer.abandoned_cart(cart.id, { seller1_workflow.id => [seller1.products.first.id] }.stringify_keys, true)

          expect(mail.html_body.sanitized).to have_text("S1 Product 1")
        end
      end

      context "when multiple workflows are provided" do
        it "sends a combined email" do
          expect do
            seller1_workflow_installment.update!(name: "Uh oh, you left something in your cart!")
            seller2_workflow_installment.update!(name: "Hurry up and complete your purchase!")
            mail = CustomerMailer.abandoned_cart(cart.id, {
              seller1_workflow.id => seller1.products.pluck(:id).first(2),
              seller2_workflow.id => seller2.products.pluck(:id),
            }.stringify_keys)
            expect(mail.to).to eq [cart.user.email]
            expect(mail.from).to eq ["noreply@#{CUSTOMERS_MAIL_DOMAIN}"]
            expect(mail.subject).to eq("You left something in your cart")
            expect(mail.html_body.sanitized).to have_text("Uh oh, you left something in your cart!")
            expect(mail.html_body.sanitized).to have_text("S1 Product 1")
            expect(mail.html_body.sanitized).to have_text("S1 Product 2")
            expect(mail.html_body.sanitized).to_not have_text("S1 Product 3")
            expect(mail.html_body.sanitized).to_not have_text("S1 Product 4")
            expect(mail.body).to have_link("John Doe", href: "http://johndoe.test.gumroad.com:31337", exact: true, count: 2)
            expect(mail.html_body.sanitized).to have_text("Hurry up and complete your purchase!")
            expect(mail.html_body.sanitized).to have_text("S2 Product 1")
            expect(mail.html_body.sanitized).to have_text("S2 Product 2")
            expect(mail.html_body.sanitized).to have_text("S2 Product 3")
            expect(mail.html_body.sanitized).to_not have_text("S2 Product 4")
            expect(mail.body).to have_link("John Smith", href: "http://johnsmith.test.gumroad.com:31337", exact: true, count: 3)
            expect(mail.body).to have_link("and 1 more product", href: checkout_url(host: UrlService.domain_with_protocol, cart_id: stubbed_cart_id), count: 1)
            expect(mail.body).to have_link("Complete checkout", href: checkout_url(host: UrlService.domain_with_protocol, cart_id: stubbed_cart_id), count: 2)
          end.to change { SentAbandonedCartEmail.count }.by(2)

          expect(SentAbandonedCartEmail.pluck(:cart_id, :installment_id)).to match_array([
                                                                                           [cart.id, seller1_workflow_installment.id],
                                                                                           [cart.id, seller2_workflow_installment.id],
                                                                                         ])
        end
      end
    end
  end

  describe "#review_response" do
    let!(:seller) { create(:named_seller, name: "Olivander") }
    let!(:product) { create(:product, user: seller) }
    let!(:buyer) { create(:named_user, name: "Harry") }
    let!(:purchase) { create(:purchase, link: product, purchaser: buyer, email: buyer.email) }
    let!(:review) { create(:product_review,  purchase:, rating: 4, message: "Here is a review.") }
    let!(:response) { create(:product_review_response, product_review: review, message: "Here is a response.", user: create(:user, name: "Clerk")) }

    it "renders the review response email" do
      mail = CustomerMailer.review_response(response)

      expect(mail.to).to contain_exactly(buyer.email)
      expect(mail.subject).to eq("Olivander responded to your review")
      expect(mail.body).to have_selector("[aria-label='4 stars']")
      expect(mail.body).to have_selector("img[src='#{ActionController::Base.helpers.image_path("email/solid-star.png")}']", count: 4)
      expect(mail.body).to have_selector("img[src='#{ActionController::Base.helpers.image_path("email/outline-star.png")}']", count: 1)
      expect(mail.body).to have_selector(".card > p", text: "Here is a review.")
      expect(mail.body).to have_selector(".card > .byline", text: "Harry")
      expect(mail.body).to have_selector(".card .card > p", text: "Here is a response.")
      expect(mail.body).to have_selector(".card .card > .byline", text: "Olivander")
      expect(mail.body).to have_link("View product", href: product.long_url)
    end

    it "reads the review, its response and the purchase from the primary, not a replica" do
      # Tests share one connection across roles, so the pin is only observable by looking at
      # which statements run while the writing-role block is open.
      pinned = false
      reads = []
      allow(ApplicationRecord).to receive(:connected_to).and_wrap_original do |original, **kwargs, &block|
        next original.call(**kwargs, &block) unless kwargs[:role] == :writing

        pinned = true
        begin
          original.call(**kwargs, &block)
        ensure
          pinned = false
        end
      end
      subscriber = ->(_name, _start, _finish, _id, payload) do
        sql = payload[:sql].to_s
        reads << [sql, pinned] if sql.match?(/FROM `product_reviews`|FROM `product_review_responses`|FROM `purchases`/)
      end

      body = ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        # ActionMailer is lazy: the render is what loads the rows, so it runs in here.
        CustomerMailer.review_response(response).html_body.encoded
      end

      expect(reads.map(&:last)).to all(be(true))
      expect(reads.map(&:first).grep(/product_review_responses/)).not_to be_empty
      expect(body).to include("Here is a response.")
    end
  end

  describe ".upcoming_call_reminder" do
    let(:call) { create(:call) }

    before do
      create(:merchant_account, user: nil, charge_processor_merchant_id: "reminder_#{SecureRandom.hex(12)}")
      call.purchase.update!(variant_attributes: [create(:variant, name: "1 hour")])
      call.purchase.seller.update!(name: "Phone Man")
      call.purchase.create_url_redirect!
    end

    it "includes details about the upcoming call" do
      mail = CustomerMailer.upcoming_call_reminder(call.id)
      expect(mail.subject).to eq("Your scheduled call with Phone Man is tomorrow!")

      expect(mail.html_body.encoded).to have_text("Your scheduled call with Phone Man is tomorrow!")
      expect(mail.html_body.encoded).to have_text("Phone Man")
      expect(mail.html_body.encoded).to have_link("View content", href: call.purchase.url_redirect.download_page_url)
      expect(mail.html_body.sanitized).to have_text("Call schedule #{call.formatted_time_range} #{call.formatted_date_range}")
      expect(mail.html_body.sanitized).to have_text("Duration 1 hour")
      expect(mail.html_body.sanitized).to have_text("Product price $1")
    end

    it "does not deliver a queued reminder after a full refund" do
      expect do
        CustomerMailer.upcoming_call_reminder(call.id).deliver_later
      end.to have_enqueued_mail(CustomerMailer, :upcoming_call_reminder).with(call.id)
      call.purchase.update!(stripe_refunded: true)
      create(:refund, purchase: call.purchase, amount_cents: call.purchase.price_cents)

      expect(call.reload.eligible_for_reminder?).to be(false)
      expect do
        perform_enqueued_jobs(only: CustomerMailer.delivery_job)
      end.not_to change(ActionMailer::Base.deliveries, :count)
    end

    it "does not deliver a queued reminder after the payment fails" do
      call.purchase.update!(purchase_state: "in_progress")
      expect(call.reload.eligible_for_reminder?).to be(true)
      expect do
        CustomerMailer.upcoming_call_reminder(call.id).deliver_later
      end.to have_enqueued_mail(CustomerMailer, :upcoming_call_reminder).with(call.id)
      call.purchase.update!(purchase_state: "failed")

      expect do
        perform_enqueued_jobs(only: CustomerMailer.delivery_job)
      end.not_to change(ActionMailer::Base.deliveries, :count)
    end

    it "does not send a reminder for a charged-back purchase" do
      call.purchase.update!(chargeback_date: Time.current)

      expect(CustomerMailer.upcoming_call_reminder(call.id).message).to be_a(ActionMailer::Base::NullMail)
    end

    it "still sends a reminder after a partial refund" do
      call.purchase.update!(stripe_partially_refunded: true)
      create(:refund, purchase: call.purchase, amount_cents: call.purchase.price_cents / 2)

      expect do
        CustomerMailer.upcoming_call_reminder(call.id).deliver_now
      end.to change(ActionMailer::Base.deliveries, :count).by(1)
      expect(ActionMailer::Base.deliveries.last.to).to eq([call.purchase.email])
    end
  end

  describe "#subscription_restarted" do
    context "memberships" do
      let(:purchase) { create(:membership_purchase) }

      it "sends an email" do
        mail = CustomerMailer.subscription_restarted(purchase.subscription.id)
        expect(mail.subject).to eq("Your subscription has been restarted.")
      end
    end

    context "installment plans" do
      let(:installment_plan_purchase) { create(:installment_plan_purchase) }
      let(:subscription) { installment_plan_purchase.subscription }

      it "sends an email" do
        mail = CustomerMailer.subscription_restarted(subscription.id)
        expect(mail.subject).to eq("Your installment plan has been restarted.")
      end
    end
  end

  describe "#subscription_magic_link" do
    let(:purchase) { create(:membership_purchase) }
    let(:subscription) { create(:subscription, original_purchase: purchase) }

    it "sends an email" do
      mail = CustomerMailer.subscription_magic_link(subscription.id, "test@example.com")
      expect(mail.to).to eq(["test@example.com"])
      expect(mail.subject).to eq("Magic Link")
    end
  end

  describe "#paypal_purchase_failed" do
    let(:purchase) { create(:membership_purchase) }

    it "sends an email" do
      mail = CustomerMailer.paypal_purchase_failed(purchase.id)
      expect(mail.to).to eq([purchase.email])
      expect(mail.subject).to eq("Your purchase with PayPal failed.")
    end
  end

  describe "#grouped_receipt" do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product, user: seller) }
    let(:purchases) { create_list(:purchase, 2, link: product, seller:) }

    # The offer and recommendation cards under each receipt also render a shared/mailers/product
    # row, and a block with exactly one recommended product looks the same as a receipt item. These
    # read the receipt's own items only, so a live recommendation result cannot change the answer.
    def receipt_item_names(body)
      Nokogiri::HTML(body)
        .css(".card:not(.recommendation):not(.product-card) table.product h4.product-name")
        .map(&:text).map(&:strip)
    end

    it "sends a grouped receipt email" do
      mail = CustomerMailer.grouped_receipt(purchases.map(&:id))
      expect(mail.to).to eq([purchases.last.email])
      expect(mail.subject).to eq("Receipts for Purchases")
    end

    context "with a free purchase from a new seller (gp#4366)" do
      let(:new_seller) { create(:user, email: "new-seller@example.com", name: "Alex") }
      let(:free_product) { create(:product, user: new_seller, price_cents: 0, name: "Starter Pack") }

      it "skips the group when the receipt would go to a gumroad.com address" do
        purchase = create(:free_purchase, link: free_product, seller: new_seller, email: "staff@gumroad.com")

        expect(CustomerMailer.grouped_receipt([purchase.id]).message).to be_a(ActionMailer::Base::NullMail)
      end

      it "skips the group when the seller name poses as Gumroad staff" do
        new_seller.update_columns(name: "Gumroad Payout Verification")
        purchase = create(:free_purchase, link: free_product, seller: new_seller, email: "buyer@example.com")

        expect(CustomerMailer.grouped_receipt([purchase.id]).message).to be_a(ActionMailer::Base::NullMail)
      end

      it "sends a normal free grouped receipt to an outside buyer" do
        purchase = create(:free_purchase, link: free_product, seller: new_seller, email: "buyer@example.com")

        expect(CustomerMailer.grouped_receipt([purchase.id]).to).to eq(["buyer@example.com"])
      end

      it "always sends a paid receipt" do
        paid_product = create(:product, user: new_seller, price_cents: 500, name: "Paid Pack")
        purchase = create(:purchase, link: paid_product, seller: new_seller, email: "staff@gumroad.com")

        expect(CustomerMailer.grouped_receipt([purchase.id]).to).to eq(["staff@gumroad.com"])
      end

      it "sends the buyer's older receipts when newer free ones are blocked" do
        other_seller = create(:named_seller, name: "Priya")
        kept_product = create(:product, user: other_seller, price_cents: 0, name: "Recipe Pack")
        kept = create(:free_purchase, link: kept_product, seller: other_seller, email: "buyer@example.com")
        new_seller.update_columns(name: "Gumroad Security Team")
        blocked = create_list(:free_purchase, CustomerMailer::GROUPED_RECEIPT_MAX_CHARGEABLES,
                              link: free_product, seller: new_seller, email: "buyer@example.com")

        mail = CustomerMailer.grouped_receipt([kept.id] + blocked.map(&:id))
        items = receipt_item_names(mail.html_body.decoded)

        expect(mail.to).to eq(["buyer@example.com"])
        expect(items).to include("Recipe Pack")
        expect(items).not_to include("Starter Pack")
      end
    end

    it "does not read a purchase's rows again when it carries its own price" do
      expect_any_instance_of(Purchase).not_to receive(:successful_purchases)

      expect(described_class.new.send(:suppress_receipt_from_unproven_seller?, build(:purchase, price_cents: 500))).to be(false)
    end

    it "checks at most the twenty receipts it can send" do
      checked = 0
      allow_any_instance_of(CustomerMailer).to receive(:suppress_receipt_from_unproven_seller?).and_wrap_original do |original, chargeable|
        checked += 1
        original.call(chargeable)
      end
      many = create_list(:purchase, CustomerMailer::GROUPED_RECEIPT_MAX_CHARGEABLES + 5, link: product, seller:)

      mail = CustomerMailer.grouped_receipt(many.map(&:id))

      expect(mail.to).to eq([many.last.email])
      expect(checked).to eq(CustomerMailer::GROUPED_RECEIPT_MAX_CHARGEABLES)
    end

    it "reads only bounded newest-first windows of a caller's match" do
      stub_const("CustomerMailer::GROUPED_RECEIPT_LOOKBACK", 1)
      stub_const("CustomerMailer::GROUPED_RECEIPT_READ_WINDOWS", 2)
      older = create(:purchase, link: product, seller:)
      allow(Charge::Chargeable).to receive(:find_by_purchase_or_charge!).and_call_original

      mail = CustomerMailer.grouped_receipt([older.id] + purchases.map(&:id))

      expect(mail.to).to eq([purchases.last.email])
      expect(Charge::Chargeable).to have_received(:find_by_purchase_or_charge!).with(purchase: purchases.last).once
      expect(Charge::Chargeable).to have_received(:find_by_purchase_or_charge!).with(purchase: purchases.first).once
      expect(Charge::Chargeable).not_to have_received(:find_by_purchase_or_charge!).with(purchase: older)
    end

    it "keeps reading windows when the newest purchases collapse into a shared charge" do
      stub_const("CustomerMailer::GROUPED_RECEIPT_LOOKBACK", 2)
      older = create(:purchase, link: create(:product, user: seller, name: "Older item"), seller:)
      create(:charge, purchases:, seller:)

      items = receipt_item_names(CustomerMailer.grouped_receipt([older.id] + purchases.map(&:id)).html_body.decoded)

      expect(items).to include("Older item")
    end

    it "leaves out the rest of the order for the new owner of one transferred item" do
      kept = create(:purchase, link: create(:product, user: seller, name: "Kept item"), seller:)
      transferred = create(:purchase, link: create(:product, user: seller, name: "Transferred item"), seller:,
                                      email: "new-owner@example.com", library_transferred_at: Time.current.iso8601)
      create(:charge, purchases: [kept, transferred], seller:)

      mail = CustomerMailer.grouped_receipt([transferred.id])

      expect(mail.to).to eq(["new-owner@example.com"])
      expect(receipt_item_names(mail.html_body.decoded)).to eq(["Transferred item"])
    end

    it "does not let failed purchases consume the read budget" do
      stub_const("CustomerMailer::GROUPED_RECEIPT_LOOKBACK", 1)
      stub_const("CustomerMailer::GROUPED_RECEIPT_READ_WINDOWS", 1)
      older = create(:purchase, link: create(:product, user: seller, name: "Older item"), seller:)
      failed = create_list(:failed_purchase, 2, link: product, seller:)

      mail = CustomerMailer.grouped_receipt([older.id] + failed.map(&:id))

      expect(mail.message).not_to be_a(ActionMailer::Base::NullMail)
      expect(receipt_item_names(mail.html_body.decoded)).to include("Older item")
    end

    it "sets Reply-To to the product's support email" do
      product.update!(support_email: "product-support@example.com")

      mail = CustomerMailer.grouped_receipt(purchases.map(&:id))

      expect(mail[:reply_to].value).to eq("product-support@example.com")
      expect(mail.html_body.decoded).to include("by replying to this email")
    end

    it "falls back to the seller's support email when the product has none" do
      seller.update!(support_email: "seller-support@example.com")

      mail = CustomerMailer.grouped_receipt(purchases.map(&:id))

      expect(mail[:reply_to].value).to eq("seller-support@example.com")
    end

    it "routes replies to support when the group spans several support addresses" do
      other_seller = create(:named_seller, support_email: "other-seller@example.com", username: "otherseller", email: "other-seller@example.com")
      other_purchase = create(:purchase, link: create(:product, user: other_seller), seller: other_seller, email: purchases.first.email)

      mail = CustomerMailer.grouped_receipt(purchases.map(&:id) + [other_purchase.id])

      expect(mail[:reply_to].value).to eq(ApplicationMailer::SUPPORT_EMAIL)
      expect(mail.html_body.decoded).to include("mailto:other-seller@example.com")
    end

    it "keeps recommendations enabled by default" do
      purchase = purchases.first
      expect(RecommendedProducts::CheckoutService).to receive(:fetch_for_receipt).with(
        purchaser: nil,
        receipt_product_ids: [product.id],
        recommender_model_name: kind_of(String),
        limit: 4,
      ).and_return([])

      CustomerMailer.grouped_receipt([purchase.id]).html_body.decoded
    end

    it "can disable recommendations for a narrowed lookup" do
      purchase = purchases.first
      expect(RecommendedProducts::CheckoutService).not_to receive(:fetch_for_receipt)

      CustomerMailer.grouped_receipt([purchase.id], recommendations: false).html_body.decoded
    end

    it "renders a test-successful empty bundle alongside paid receipts without failed items" do
      bundle = create(:product, :bundle, name: "Receipt sample bundle", user: seller)
      bundle.bundle_products.each(&:mark_deleted!)
      test_purchase = create(:test_purchase, link: bundle, email: "buyer@example.com")
      order = create(:order, purchases: [test_purchase])
      create(:charge, order:, purchases: [test_purchase], seller:)
      test_purchase.create_artifacts_and_send_receipt!
      failed_purchase = create(:failed_purchase, link: create(:product, name: "Failed receipt item", user: seller))
      failed_order = create(:order, purchases: [failed_purchase])
      create(:charge, order: failed_order, purchases: [failed_purchase], seller:)

      mail = CustomerMailer.grouped_receipt(purchases.map(&:id) + [test_purchase.id, failed_purchase.id])
      body = mail.html_body.decoded

      receipt_items = receipt_item_names(body)
      expect(receipt_items).to contain_exactly("Receipt sample bundle", product.name, product.name)
    end

    it "skips failed purchases whose charge has no successful purchases" do
      failed_purchase = create(:failed_purchase, link: product, seller:)
      charge = create(:charge, seller:)
      charge.purchases << failed_purchase
      charge.order.purchases << failed_purchase

      mail = CustomerMailer.grouped_receipt(purchases.map(&:id) + [failed_purchase.id])
      # Rendering the body is what crashed before the fix (the receipt template
      # dereferences the charge's first successful purchase, which was nil).
      expect { mail.message.to_s }.not_to raise_error
      expect(mail.to).to eq([purchases.last.email])
    end

    it "does not send an email when no purchase is successful" do
      failed_purchase = create(:failed_purchase, link: product, seller:)
      charge = create(:charge, seller:)
      charge.purchases << failed_purchase
      charge.order.purchases << failed_purchase

      mail = CustomerMailer.grouped_receipt([failed_purchase.id])
      expect(mail.message).to be_a(ActionMailer::Base::NullMail)
    end

    it "drops a chargeable whose charge has no successful purchase left" do
      charge = create(:charge, seller:)
      charge.purchases << purchases
      # The state filter admits these purchases as successful, then they leave that state (a refund
      # or chargeback landing mid-send) before the receipt reads are pinned.
      allow_any_instance_of(CustomerMailer).to receive(:renderable_chargeables).and_wrap_original do |original, chargeables|
        renderable = original.call(chargeables)
        purchases.each { |purchase| purchase.update!(purchase_state: "failed") }
        renderable
      end

      expect(CustomerMailer.grouped_receipt(purchases.map(&:id)).message).to be_a(ActionMailer::Base::NullMail)
    end

    it "does not take the send claim when the whole receipt set drops out before render" do
      charge = create(:charge, seller:)
      charge.purchases << purchases
      allow_any_instance_of(CustomerMailer).to receive(:renderable_chargeables).and_wrap_original do |original, chargeables|
        renderable = original.call(chargeables)
        purchases.each { |purchase| purchase.update!(purchase_state: "failed") }
        renderable
      end

      expect_any_instance_of(CustomerMailer).not_to receive(:claim_grouped_receipt_send)

      expect(CustomerMailer.grouped_receipt(purchases.map(&:id)).message).to be_a(ActionMailer::Base::NullMail)
    end

    it "eager loads charges and orders to avoid N+1 queries" do
      purchases_with_charges = Array.new(3) do
        purchase = create(:purchase, link: product, seller:)
        charge = create(:charge, seller:)
        charge.purchases << purchase
        charge.order.purchases << purchase
        purchase
      end

      queries = []
      callback = lambda { |_name, _start, _finish, _id, payload|
        queries << payload[:sql] if payload[:sql] && !payload[:name]&.match?(/SCHEMA|TRANSACTION/)
      }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        CustomerMailer.grouped_receipt(purchases_with_charges.map(&:id)).message
      end

      charge_queries = queries.select { |sql| sql.match?(/FROM `charges`/i) }
      order_queries = queries.select { |sql| sql.match?(/FROM `orders`/i) }
      expect(charge_queries.size).to be <= 2
      expect(order_queries.size).to be <= 2
    end

    it "resolves renderability in the same number of queries however many receipts are in the group" do
      chargeables = Array.new(5) do
        purchase = create(:purchase, link: product, seller:)
        charge = create(:charge, seller:)
        charge.purchases << purchase
        charge.order.purchases << purchase
        Charge::Chargeable.find_by_purchase_or_charge!(purchase:)
      end

      count_purchase_queries = lambda do |group|
        queries = []
        callback = lambda { |_name, _start, _finish, _id, payload|
          queries << payload[:sql] if payload[:sql] && !payload[:name]&.match?(/SCHEMA|TRANSACTION/)
        }

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          CustomerMailer.new.send(:renderable_chargeables, group)
        end

        queries.count { |sql| sql.match?(/FROM `purchases`|FROM `charge_purchases`/i) }
      end

      expect(count_purchase_queries.call(chargeables.first(1))).to eq(count_purchase_queries.call(chargeables))
    end

    it "caps the number of rendered receipts, keeping the newest purchases" do
      stub_const("CustomerMailer::GROUPED_RECEIPT_MAX_CHARGEABLES", 2)
      many = create_list(:purchase, 4, link: product, seller:)

      body = CustomerMailer.grouped_receipt(many.map(&:id)).message.decoded

      expect(body.scan("Order ID").size).to eq(2)
      expect(body).to include(many[2].external_id_for_invoice)
      expect(body).to include(many[3].external_id_for_invoice)
      expect(body).not_to include(many[0].external_id_for_invoice)
      expect(body).not_to include(many[1].external_id_for_invoice)
    end

    it "sends only once for the same recipient and receipt set (retry after successful SMTP handoff must not re-deliver)" do
      first = CustomerMailer.grouped_receipt(purchases.map(&:id))
      expect(first.to).to eq([purchases.last.email])

      second = CustomerMailer.grouped_receipt(purchases.map(&:id))
      expect(second.message).to be_a(ActionMailer::Base::NullMail)
    end

    it "still sends when the send-once store is unavailable" do
      allow($redis).to receive(:set).and_raise(Redis::CannotConnectError)
      allow(ErrorNotifier).to receive(:notify)

      mail = CustomerMailer.grouped_receipt(purchases.map(&:id))
      expect(mail.to).to eq([purchases.last.email])
      expect(ErrorNotifier).to have_received(:notify)
    end

    it "allows a different receipt set for the same recipient" do
      CustomerMailer.grouped_receipt(purchases.map(&:id))

      other_purchase = create(:purchase, link: product, seller:, email: purchases.last.email)
      mail = CustomerMailer.grouped_receipt(purchases.map(&:id) + [other_purchase.id])
      expect(mail.to).to eq([other_purchase.email])
    end

    it "renders the same receipt selection for repeated identical calls" do
      stub_const("CustomerMailer::GROUPED_RECEIPT_MAX_CHARGEABLES", 2)
      many = create_list(:purchase, 4, link: product, seller:)

      selections = 2.times.map do
        $redis.flushdb
        body = CustomerMailer.grouped_receipt(many.map(&:id).shuffle).message.decoded
        many.select { body.include?(_1.external_id_for_invoice) }.map(&:id)
      end

      expect(selections.uniq.size).to eq(1)
      expect(selections.first.size).to eq(2)
    end
  end

  describe "#refund" do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product, user: seller) }
    let(:purchase) { create(:purchase, link: product, seller:) }

    it "sends a refund email" do
      mail = CustomerMailer.refund("test@example.com", product.id, purchase.id)
      expect(mail.to).to eq(["test@example.com"])
      expect(mail.subject).to eq("You have been refunded.")
    end

    context "when the purchase was charged in the buyer's own currency" do
      before do
        create(:purchase_presentment, purchase:, presentment_currency: Currency::CAD, presentment_price_cents: 28_83, presentment_gumroad_tax_cents: 0, presentment_total_cents: 28_83)
      end

      it "shows the buyer-currency purchase total with the canonical USD total alongside" do
        mail = CustomerMailer.refund("test@example.com", product.id, purchase.id)
        expect(mail.html_body.encoded).to include("CAD$28.83")
        expect(mail.html_body.encoded).to include("(#{purchase.formatted_total_transaction_amount} USD)")
      end

      it "shows the full purchase total even when earlier partial refunds preceded this one" do
        # A tax-only or partial refund before the final refund must not shrink the
        # "your purchase ... for <amount>" figure — that copy describes the original
        # purchase, not the last refund's remainder.
        create(:refund, purchase:, amount_cents: 0, gumroad_tax_cents: 1_50, total_transaction_cents: 1_50)
        mail = CustomerMailer.refund("test@example.com", product.id, purchase.id)
        expect(mail.html_body.encoded).to include("for CAD$28.83")
      end
    end

    context "when the purchase has no presentment record" do
      it "renders the canonical amount exactly as before" do
        mail = CustomerMailer.refund("test@example.com", product.id, purchase.id)
        expect(mail.html_body.encoded).to include("for #{purchase.formatted_total_transaction_amount} on Gumroad")
        expect(mail.html_body.encoded).not_to include("USD)")
      end
    end

    context "when the product's display currency is not USD" do
      let(:product) { create(:product, user: seller, price_currency_type: Currency::EUR) }

      before do
        purchase.update!(displayed_price_currency_type: Currency::EUR, rate_converted_to_usd: 0.9)
        create(:purchase_presentment, purchase:, presentment_currency: Currency::CAD, presentment_price_cents: 28_83, presentment_gumroad_tax_cents: 0, presentment_total_cents: 28_83)
      end

      it "formats the amount labeled USD in dollars, not the display currency" do
        mail = CustomerMailer.refund("test@example.com", product.id, purchase.id)
        usd_total = MoneyFormatter.format(purchase.total_transaction_cents, :usd, no_cents_if_whole: true, symbol: true)
        expect(mail.html_body.encoded).to include("(#{usd_total} USD)")
        expect(mail.html_body.encoded).not_to include("(#{purchase.formatted_total_transaction_amount} USD)")
      end
    end
  end

  describe "#partial_refund" do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product, user: seller) }
    let(:purchase) { create(:purchase, link: product, seller:) }

    it "sends a partial refund email" do
      mail = CustomerMailer.partial_refund("test@example.com", product.id, purchase.id, 500, "partially")
      expect(mail.to).to eq(["test@example.com"])
      expect(mail.subject).to eq("You have been partially refunded.")
      expect(mail.html_body.encoded).to include("$5")
    end

    it "sends replies to the seller's support email when one is set" do
      seller.update!(support_email: "help@example.com")
      mail = CustomerMailer.partial_refund("test@example.com", product.id, purchase.id, 500, "partially")
      expect(mail.reply_to).to eq(["help@example.com"])
    end

    it "sends replies to the seller's account email when no support email is set" do
      mail = CustomerMailer.partial_refund("test@example.com", product.id, purchase.id, 500, "partially")
      expect(mail.reply_to).to eq([seller.form_email])
    end

    context "when the refund carries a presentment amount" do
      before do
        create(:purchase_presentment, purchase:, presentment_currency: Currency::CAD)
      end

      it "shows the buyer-currency refund amount and purchase total with USD alongside" do
        mail = CustomerMailer.partial_refund("test@example.com", product.id, purchase.id, 500, "partially", 7_15, Currency::CAD)
        expect(mail.html_body.encoded).to include("partial refund of CAD$7.15 ($5 USD)")
        expect(mail.html_body.encoded).to include("#{purchase.formatted_buyer_presentment_total} (#{purchase.formatted_total_transaction_amount} USD) purchase")
      end
    end

    context "when the refund is in Korean won" do
      before do
        # The :purchase factory resolves its merchant account via MerchantAccount.gumroad, which
        # is nil in a database no earlier example has seeded; a paid purchase then fails
        # financial_transaction_validation. Seed it here so this example passes in isolation.
        MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) ||
          create(:merchant_account, user: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id)
        # Presentment cents are Stripe charge units: whole won, not the 1/100 won Gumroad stores.
        create(:purchase_presentment, purchase:, presentment_currency: Currency::KRW, presentment_price_cents: 13_889, presentment_gumroad_tax_cents: 0, presentment_total_cents: 13_889, presentment_gumroad_amount_cents: 1_389)
      end

      it "shows the refund in whole won with the USD amount alongside" do
        mail = CustomerMailer.partial_refund("test@example.com", product.id, purchase.id, 500, "partially", 6_945, Currency::KRW)
        expect(mail.html_body.encoded).to include("partial refund of ₩6,945 ($5 USD)")
        expect(mail.html_body.encoded).to include("for your ₩13,889 (#{purchase.formatted_total_transaction_amount} USD) purchase")
        expect(mail.html_body.encoded).not_to include("₩69.45")
      end
    end

    context "when the refund has no presentment amount" do
      it "renders the canonical amounts exactly as before" do
        mail = CustomerMailer.partial_refund("test@example.com", product.id, purchase.id, 500, "partially", nil, nil)
        expect(mail.html_body.encoded).to include("partial refund of $5 for your #{purchase.formatted_total_transaction_amount} purchase")
        expect(mail.html_body.encoded).not_to include("USD)")
      end
    end

    context "when PayPal charged the purchase in euros" do
      let(:purchase) do
        create(:purchase, link: product, seller:, price_cents: 56_31, charge_processor_id: PaypalChargeProcessor.charge_processor_id,
                          merchant_account: create(:merchant_account_paypal, currency: "eur"),
                          paypal_charge_currency_amounts: { "currency" => "eur", "price_cents" => 52_00, "tip_cents" => 0, "seller_tax_cents" => 0,
                                                            "gumroad_tax_cents" => 0, "shipping_cents" => 0, "total_cents" => 52_00 })
      end

      it "states the refund and the purchase total in euros, with USD alongside each" do
        mail = CustomerMailer.partial_refund("test@example.com", product.id, purchase.id, 28_15, "partially", 26_00, "eur")
        expect(mail.html_body.encoded).to include("You received a partial refund of €26 ($28.15 USD) for your €52 ($56.31 USD) purchase of #{product.name}.")
      end

      it "keeps the canonical amounts when the refund has no charge-currency amount" do
        mail = CustomerMailer.partial_refund("test@example.com", product.id, purchase.id, 28_15, "partially", nil, nil)
        expect(mail.html_body.encoded).to include("You received a partial refund of $28.15 for your $56.31 purchase of #{product.name}.")
      end
    end

    context "when the purchase was not charged by PayPal in another currency" do
      it "leaves the Stripe presentment sentence unchanged" do
        create(:purchase_presentment, purchase:, presentment_currency: Currency::CAD)
        mail = CustomerMailer.partial_refund("test@example.com", product.id, purchase.id, 500, "partially", 7_15, Currency::CAD)
        expect(mail.html_body.encoded).to include("You received a partial refund of CAD$7.15 ($5 USD) for your #{purchase.formatted_buyer_presentment_total} (#{purchase.formatted_total_transaction_amount} USD) purchase of #{product.name}. It may take up to 3-7 days to show up in your account.")
      end

      it "leaves the USD sentence unchanged" do
        purchase.update!(charge_processor_id: PaypalChargeProcessor.charge_processor_id)
        mail = CustomerMailer.partial_refund("test@example.com", product.id, purchase.id, 500, "partially", nil, nil)
        expect(mail.html_body.encoded).to include("You received a partial refund of $5 for your #{purchase.formatted_total_transaction_amount} purchase of #{product.name}. It may take up to 3-7 days to show up in your account.")
      end
    end

    context "when the product's display currency is not USD" do
      let(:product) { create(:product, user: seller, price_currency_type: Currency::EUR) }

      before do
        purchase.update!(displayed_price_currency_type: Currency::EUR, rate_converted_to_usd: 0.9)
        create(:purchase_presentment, purchase:, presentment_currency: Currency::CAD)
      end

      it "formats the amounts labeled USD in dollars, not the product currency" do
        mail = CustomerMailer.partial_refund("test@example.com", product.id, purchase.id, 500, "partially", 7_15, Currency::CAD)
        usd_total = MoneyFormatter.format(purchase.total_transaction_cents, :usd, no_cents_if_whole: true, symbol: true)
        expect(mail.html_body.encoded).to include("partial refund of CAD$7.15 ($5 USD)")
        expect(mail.html_body.encoded).to include("(#{usd_total} USD) purchase")
      end
    end
  end

  describe "#send_to_kindle" do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product_with_pdf_file, user: seller) }
    let(:product_file) { product.product_files.first }

    before do
      allow_any_instance_of(Aws::S3::Object).to receive(:download_file) do |_, path|
        File.write(path, "test content")
      end
    end

    it "sends a kindle email" do
      mail = CustomerMailer.send_to_kindle("kindle@kindle.com", product_file.id)
      expect(mail.to).to eq(["kindle@kindle.com"])
      expect(mail.subject).to eq("convert")
      expect(mail.attachments.first.filename).to eq(product_file.s3_filename)
    end

    it "names the attachment with the type of a file stored without an extension" do
      typed_file = create(:readable_document, link: product, url: "#{S3_BASE_URL}attachments/#{SecureRandom.hex}/original/Synthetic Book")

      mail = CustomerMailer.send_to_kindle("kindle@kindle.com", typed_file.id)

      expect(mail.attachments.first.filename).to eq("Synthetic Book.pdf")
      expect(mail.attachments.first.mime_type).to eq("application/pdf")
    end

    context "when the file is stamp-enabled" do
      let(:purchase) { create(:free_purchase, link: product) }
      let(:url_redirect) { create(:url_redirect, link: product, purchase:) }

      before do
        product_file.update!(pdf_stamp_enabled: true)
      end

      it "attaches the stamped PDF instead of the original file" do
        stamped_pdf = create(:stamped_pdf, url_redirect:, product_file:)

        expect_any_instance_of(StampedPdf).to receive(:s3_object).and_call_original
        expect(product_file).to_not receive(:s3_object)
        allow(ProductFile).to receive(:find).with(product_file.id).and_return(product_file)

        mail = CustomerMailer.send_to_kindle("kindle@kindle.com", product_file.id, url_redirect.id)
        expect(mail.to).to eq(["kindle@kindle.com"])
        expect(mail.attachments.first.filename).to eq(product_file.s3_filename)
        expect(stamped_pdf.reload).to be_present
      end

      it "does not send the email when the stamped PDF is missing" do
        expect(ErrorNotifier).to receive(:notify).with(
          "CustomerMailer#send_to_kindle: stamped PDF unavailable, not sending",
          product_file_id: product_file.id,
          url_redirect_id: url_redirect.id
        )

        mail = CustomerMailer.send_to_kindle("kindle@kindle.com", product_file.id, url_redirect.id)
        expect(mail.message).to be_a(ActionMailer::Base::NullMail)
      end

      it "does not send the email without url_redirect context" do
        expect(ErrorNotifier).to receive(:notify).with(
          "CustomerMailer#send_to_kindle: stamped PDF unavailable, not sending",
          product_file_id: product_file.id,
          url_redirect_id: nil
        )

        mail = CustomerMailer.send_to_kindle("kindle@kindle.com", product_file.id, nil)
        expect(mail.message).to be_a(ActionMailer::Base::NullMail)
      end

      it "attaches the original file for legacy two-argument jobs queued before the stamping change" do
        # Jobs enqueued before this code shipped serialize only two arguments;
        # they must keep the old behavior instead of silently sending nothing.
        expect_any_instance_of(ProductFile).to receive(:s3_object).and_call_original

        mail = CustomerMailer.send_to_kindle("kindle@kindle.com", product_file.id)
        expect(mail.to).to eq(["kindle@kindle.com"])
        expect(mail.attachments.first.filename).to eq(product_file.s3_filename)
      end
    end
  end

  describe "ZIP emails" do
    let(:seller) { create(:named_seller) }
    let(:bundle) { create(:product, :bundle, user: seller, name: "Big bundle") }
    let(:purchase) { create(:purchase, link: bundle, seller:, email: "customer@example.com") }

    before { purchase.create_url_redirect! }

    it "sends the link to the ready ZIP" do
      mail = CustomerMailer.zip_ready(purchase.url_redirect.id)

      expect(mail.to).to eq(["customer@example.com"])
      expect(mail.subject).to eq("Your ZIP of Big bundle is ready")
      expect(mail[:from].value).to eq("#{seller.name} <noreply@#{CUSTOMERS_MAIL_DOMAIN}>")
      expect(mail[:reply_to].value).to eq(bundle.support_email_or_default)
      body = mail.html_body.encoded
      expect(body).to include("Your ZIP is ready")
      expect(body).to include("Your ZIP of <strong>Big bundle</strong> is ready to download.")
      expect(body).to include(url_redirect_download_archive_url(purchase.url_redirect.token))
    end

    it "loads the ZIP email records on the primary" do
      redirect_id = purchase.url_redirect.id
      tables = []
      capture = ->(event) { tables.concat(event.payload[:sql].scan(/FROM `(url_redirects|purchases|links)`/).flatten) }
      allow(ApplicationRecord).to receive(:connected_to).and_wrap_original do |original, **args, &block|
        next original.call(**args, &block) unless args[:role] == :writing

        ActiveSupport::Notifications.subscribed(capture, "sql.active_record") { original.call(**args, &block) }
      end

      CustomerMailer.zip_failed(redirect_id).html_body.encoded
      expect(tables).to include("url_redirects", "purchases", "links")
    end

    it "links guest buyers to the download page for their purchase" do
      purchase.update!(purchaser: nil)
      body = CustomerMailer.zip_failed(purchase.url_redirect.id).html_body.encoded

      expect(body).to include(purchase.url_redirect.download_page_url)
      expect(body).not_to include(library_url(bundles: bundle.external_id))
    end

    it "points to the Library when the ZIP could not be built" do
      purchase.update!(purchaser: create(:user))
      mail = CustomerMailer.zip_failed(purchase.url_redirect.id)

      expect(mail.to).to eq(["customer@example.com"])
      expect(mail.subject).to eq("We couldn't prepare your ZIP of Big bundle")
      body = mail.html_body.encoded
      expect(body).to include("You can still download each product separately.")
      expect(body).to include(library_url(bundles: bundle.external_id))
    end
  end

  describe "#files_ready_for_download" do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product, user: seller) }
    let(:purchase) { create(:purchase, link: product, seller:, email: "customer@example.com") }

    before { purchase.create_url_redirect! }

    it "sends the email with correct headers and content" do
      mail = CustomerMailer.files_ready_for_download(purchase.id)

      expect(mail.to).to eq(["customer@example.com"])
      expect(mail.subject).to eq("Your files are ready for download!")
      expect(mail[:from].value).to eq("#{seller.name} <noreply@#{CUSTOMERS_MAIL_DOMAIN}>")
      expect(mail[:reply_to].value).to eq(product.support_email_or_default)

      body = mail.html_body.encoded
      expect(body).to include("Your files are ready for download!")
      expect(body).to include(product.name)
      expect(body).to include(purchase.url_redirect.download_page_url)
      expect(body).to include("Contact Seller by replying to this email.")
    end

    it "reads the purchase and its download page from the primary, not a replica" do
      # Tests share one connection across roles, so the pin is only observable by looking at
      # which statements run while the writing-role block is open.
      pinned = false
      reads = []
      allow(ApplicationRecord).to receive(:connected_to).and_wrap_original do |original, **kwargs, &block|
        next original.call(**kwargs, &block) unless kwargs[:role] == :writing

        pinned = true
        begin
          original.call(**kwargs, &block)
        ensure
          pinned = false
        end
      end
      subscriber = ->(_name, _start, _finish, _id, payload) do
        sql = payload[:sql].to_s
        reads << [sql, pinned] if sql.match?(/FROM `purchases`|FROM `url_redirects`/)
      end

      body = ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        # ActionMailer is lazy: the render is what loads the rows, so it runs in here.
        CustomerMailer.files_ready_for_download(purchase.id).html_body.encoded
      end

      expect(reads.map(&:last)).to all(be(true))
      expect(reads.map(&:first).grep(/url_redirects/)).not_to be_empty
      expect(body).to include(purchase.url_redirect.download_page_url)
    end
  end
end
