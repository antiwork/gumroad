# frozen_string_literal: true

require "spec_helper"

describe PartnerMigrationNotificationJob do
  let(:seller) { create(:user, email: "seller@example.com") }
  let(:partner_application) { create(:oauth_application, owner: create(:user), name: "Example App", is_partner: true, confidential: true, scopes: "partner_api") }
  let(:migration) do
    products, = PartnerMigration.normalize_products([{ external_product_id: "Texture Pack", name: "Texture Pack", price: 500 }, { external_product_id: "Brush Set", name: "Brush Set", price: 500 }])
    migration, = PartnerMigration.create_for!(oauth_application: partner_application, external_user_id: "seller-1", products:)
    migration.claim!(seller, expected_code_digest: migration.code_digest)
    migration.update!(status: PartnerMigration::STATUS_COMPLETED, completed_at: Time.current, results: {
                        "0" => { "product_id" => "texture-pack" }, "1" => { "product_id" => "brush-set" },
                      })
    migration
  end

  it "lists the products that did not import and the skipped ones, for an import that the seller started" do
    products, = PartnerMigration.normalize_products([{ external_product_id: "10", name: "Icon Pack", price: 500 }, { external_product_id: "11", name: "Brush Set", price: 500 }])
    own, = PartnerMigration.create_for!(oauth_application: PartnerMigration.lemon_squeezy_application, external_user_id: "77", products:)
    own.update!(skipped_products: [{ "name" => "Membership", "reason" => "Subscriptions are not imported." }])
    own.claim!(seller, expected_code_digest: own.code_digest)
    own.update!(status: PartnerMigration::STATUS_FAILED, completed_at: Time.current, results: { "0" => { "product_id" => "icon-pack" }, "1" => { "error" => "The file could not be downloaded." } })

    described_class.new.perform(own.id)

    body = ActionMailer::Base.deliveries.sole.body.encoded
    expect(body).to include("Run the import again to retry them.")
    expect(body).to include("Brush Set: The file could not be downloaded.")
    expect(body).to include("Membership: Subscriptions are not imported.")
    expect(body).not_to include("Icon Pack:")
  end

  it "says what an imported project lacks, and stops after the first products" do
    stub_const("PartnerMigration::REPORT_SIZE", 1)
    products, = PartnerMigration.normalize_products([{ external_product_id: "1", name: "Forest Pack", price: 0 }, { external_product_id: "2", name: "City Pack", price: 0 }])
    own, = PartnerMigration.create_for!(oauth_application: PartnerMigration.itch_io_application, external_user_id: "77", products:)
    own.claim!(seller, expected_code_digest: own.code_digest)
    notes = ["The file \"trees.zip\" could not be downloaded."]
    own.update!(status: PartnerMigration::STATUS_COMPLETED, completed_at: Time.current, results: { "0" => { "product_id" => "forest", "notes" => notes }, "1" => { "product_id" => "city", "notes" => notes } })

    described_class.new.perform(own.id)

    text = Nokogiri::HTML(ActionMailer::Base.deliveries.sole.html_part.decoded).text.squish
    expect(text).to include("Your products from itch.io are on Gumroad as drafts.")
    expect(text).to include("Forest Pack The file \"trees.zip\" could not be downloaded.")
    expect(text).to include("and 1 more product.")
    expect(text).not_to include("City Pack")
  end

  it "says a reason that many projects share once, and tells the seller to delete the key" do
    products, = PartnerMigration.normalize_products([{ external_product_id: "1", name: "Forest Pack", price: 0 }, { external_product_id: "2", name: "City Pack", price: 0 }])
    own, = PartnerMigration.create_for!(oauth_application: PartnerMigration.itch_io_application, external_user_id: "78", products:)
    own.claim!(seller, expected_code_digest: own.code_digest)
    own.update!(status: PartnerMigration::STATUS_COMPLETED, completed_at: Time.current, results: { "0" => { "product_id" => "forest", "notes" => ["No page.", "No trees."] }, "1" => { "product_id" => "city", "notes" => ["No page."] } })

    described_class.new.perform(own.id)

    text = Nokogiri::HTML(ActionMailer::Base.deliveries.sole.html_part.decoded).text.squish
    expect(text).to include("No page. Forest Pack City Pack Forest Pack No trees.")
    expect(text).to include("You can now delete the itch.io API key that you made for this import.")
  end

  it "sends one email for a catalog in parts, once every part finished" do
    export = ->(part, name) do
      products, = PartnerMigration.normalize_products([{ external_product_id: name, name:, price: 500 }])
      PartnerMigration.create_for!(oauth_application: partner_application, external_user_id: "seller-2", products:, part:).first
    end
    head = export.call(1, "Texture Pack")
    second = export.call(2, "Sculpt Kit")
    head.reload.claim!(seller, expected_code_digest: head.code_digest)
    head.update!(status: PartnerMigration::STATUS_COMPLETED, completed_at: Time.current)

    described_class.new.perform(head.id)
    expect(ActionMailer::Base.deliveries).to be_empty

    second.update!(status: PartnerMigration::STATUS_FAILED, completed_at: Time.current)
    part_row_loads = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      part_row_loads << payload[:sql] if payload[:sql].match?(/SELECT `partner_migrations`\.\* .*ORDER BY `partner_migrations`\.`part`/)
    end
    described_class.new.perform(second.id)
    described_class.new.perform(head.id)
    ActiveSupport::Notifications.unsubscribe(subscriber)

    # A part's catalog can have 500 products, so the job reads only the columns that it needs.
    expect(part_row_loads).to be_empty

    expect(ActionMailer::Base.deliveries.sole.subject).to eq("Some products did not import")
    expect([head.reload, second.reload].map(&:notified_at)).to all(be_present)
  end

  it "does not email a new account again when its import completes, because the setup email covered it" do
    migration.update!(account_created: true, account_setup_token_digest: "pending", account_setup_password_digest: PartnerMigration.digest(seller.encrypted_password))

    described_class.new.perform(migration.id)

    expect(ActionMailer::Base.deliveries).to be_empty
    expect(migration.reload.notified_at).to be_present
  end

  it "emails a new account whose setup link expired, so the seller still hears that the import finished" do
    migration.update!(account_created: true, account_setup_token_digest: "pending", account_setup_password_digest: PartnerMigration.digest(seller.encrypted_password), claimed_at: (PartnerMigration::ACCOUNT_SETUP_EXPIRES_IN + 1.minute).ago)

    described_class.new.perform(migration.id)

    expect(ActionMailer::Base.deliveries.sole.subject).to eq("Your products are ready to review")
  end

  it "emails a new account that already set its password, for example after a retry" do
    migration.update!(account_created: true, account_setup_token_digest: nil)

    described_class.new.perform(migration.id)

    expect(ActionMailer::Base.deliveries.sole.subject).to eq("Your products are ready to review")
  end

  it "emails a new account when its import needs attention" do
    migration.update!(account_created: true, account_setup_token_digest: "pending", account_setup_password_digest: PartnerMigration.digest(seller.encrypted_password), status: PartnerMigration::STATUS_FAILED)

    described_class.new.perform(migration.id)

    mail = ActionMailer::Base.deliveries.sole
    expect(mail.subject).to eq("Some products did not import")
    expect(Capybara.string(mail.html_part.body.decoded)).to have_text("first set your password with the link in the email \"Your Gumroad account is ready\"")
  end

  it "emails the account once with a link and keeps import details behind authentication" do
    2.times { described_class.new.perform(migration.id) }

    mail = ActionMailer::Base.deliveries.sole
    body = Capybara.string(mail.html_part.body.decoded)
    expect(mail.to).to eq([seller.email])
    expect(mail.subject).to eq("Your products are ready to review")
    expect(body).to have_text("Your products from Example App are on Gumroad as drafts.")
    expect(body).not_to have_text("Texture Pack")
    products_url = Rails.application.routes.url_helpers.products_url(host: DOMAIN, protocol: PROTOCOL)
    expect(body).to have_link("Review drafts", href: products_url)
    expect(migration.reload.notified_at).to be_present
  end

  it "reminds a seller of products with license keys to update their app before they publish" do
    email = -> { CreatorMailer.partner_migration_finished(migration.id, recipient: seller.email).body.decoded }
    expect(email.call).not_to include("license")

    migration.update!(products: [migration.products.first.merge("license_keys" => true)])

    expect(Capybara.string(email.call)).to have_text("Before you publish a product with license keys, update your app to also accept keys from Gumroad.")
  end

  it "reports a partial import and sends an updated result after an automatic retry" do
    migration.update!(status: PartnerMigration::STATUS_FAILED, results: {
                        "0" => { "product_id" => "texture-pack" }, "1" => { "error" => "The file link expired." },
                      })
    described_class.new.perform(migration.id)

    mail = ActionMailer::Base.deliveries.sole
    body = Capybara.string(mail.html_part.body.decoded)
    expect(mail.subject).to eq("Some products did not import")
    expect(body).to have_text("We try them again when Example App sends them again.")

    migration.reload.retry_failed_products!
    described_class.new.perform(migration.id)
    expect(ActionMailer::Base.deliveries.size).to eq(1)
    expect(migration.reload).to have_attributes(notified_at: nil, completed_at: nil)

    migration.update!(status: PartnerMigration::STATUS_COMPLETED, completed_at: Time.current, results: {
                        "0" => { "product_id" => "texture-pack" }, "1" => { "product_id" => "brush-set" },
                      })
    described_class.new.perform(migration.id)

    expect(ActionMailer::Base.deliveries.size).to eq(2)
    expect(ActionMailer::Base.deliveries.last.subject).to eq("Your products are ready to review")
  end

  it "emails a failure once, however often the partner sends the export again" do
    failed_results = { "0" => { "product_id" => "texture-pack" }, "1" => { "error" => "The file link expired." } }
    migration.update!(status: PartnerMigration::STATUS_FAILED, results: failed_results)
    described_class.new.perform(migration.id)

    2.times do
      migration.reload.retry_failed_products!
      migration.update!(status: PartnerMigration::STATUS_FAILED, completed_at: Time.current, results: failed_results)
      described_class.new.perform(migration.id)
    end

    expect(ActionMailer::Base.deliveries.map(&:subject)).to eq(["Some products did not import"])
    expect(migration.reload.notified_at).to be_present
  end

  it "sends to the checked address if the account changes its email while the mailer starts" do
    migration
    recipient = seller.form_email
    allow(CreatorMailer).to receive(:partner_migration_finished).and_wrap_original do |original, id, **kwargs|
      seller.update!(email: "replacement@example.com")
      original.call(id, **kwargs)
    end

    described_class.new.perform(migration.id)

    expect(ActionMailer::Base.deliveries.sole.to).to eq([recipient])
  end

  it "retries a temporary email failure without recording a successful notification" do
    allow_any_instance_of(Mail::Message).to receive(:deliver).and_raise(Net::SMTPServerBusy.new("450 try later"))

    expect { described_class.new.perform(migration.id) }.to raise_error(Net::SMTPServerBusy)
    expect(migration.reload).to have_attributes(notified_at: nil, notification_failed_email: nil)

    allow_any_instance_of(Mail::Message).to receive(:deliver).and_call_original
    described_class.new.perform(migration.id)

    expect(ActionMailer::Base.deliveries.size).to eq(1)
    expect(migration.reload.notified_at).to be_present
  end

  it "stops retrying a permanent rejection without recording a successful notification" do
    allow_any_instance_of(Mail::Message).to receive(:deliver).and_raise(Net::SMTPFatalError.new("550 rejected"))

    2.times { described_class.new.perform(migration.id) }

    expect(ActionMailer::Base.deliveries).to be_empty
    expect(migration.reload).to have_attributes(notified_at: nil, notification_failed_email: seller.form_email)
  end

  it "recovers a rejected notification after the account confirms a new email" do
    allow_any_instance_of(Mail::Message).to receive(:deliver).and_raise(Net::SMTPFatalError.new("550 rejected"))
    described_class.new.perform(migration.id)
    seller.update!(email: "corrected@example.com")
    seller.confirm
    allow_any_instance_of(Mail::Message).to receive(:deliver).and_call_original

    travel_to 15.minutes.from_now do
      DispatchPendingPartnerMigrationNotificationsJob.new.perform
      described_class.drain
    end

    expect(ActionMailer::Base.deliveries.sole.to).to eq(["corrected@example.com"])
    expect(migration.reload.notified_at).to be_present
  end

  it "uses the address shown for an account with a pending email confirmation" do
    migration
    seller.update_columns(email: nil, unconfirmed_email: "pending@example.com", provider: "apple")

    described_class.new.perform(migration.id)

    expect(ActionMailer::Base.deliveries.sole.to).to eq(["pending@example.com"])
  end

  it "keeps the notification pending if the account removes its email after the import starts" do
    migration
    seller.update_columns(email: nil, unconfirmed_email: nil, provider: "apple")

    described_class.new.perform(migration.id)

    expect(ActionMailer::Base.deliveries).to be_empty
    expect(migration.reload).to have_attributes(notified_at: nil, notification_failed_email: nil)
  end

  it "does not email a suspended account" do
    migration
    seller.update!(user_risk_state: "suspended_for_fraud")

    described_class.new.perform(migration.id)

    expect(ActionMailer::Base.deliveries).to be_empty
    expect(migration.reload.notified_at).to be_nil
  end
end
