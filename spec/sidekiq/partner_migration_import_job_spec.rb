# frozen_string_literal: true

require "spec_helper"

describe PartnerMigrationImportJob do
  let(:partner_application) { create(:oauth_application, owner: create(:user), is_partner: true, confidential: true, scopes: "partner_api") }
  let(:seller) { create(:user) }
  let(:image) { File.binread(Rails.root.join("spec/support/fixtures/smilie.png")) }
  let(:remote_files) do
    {
      "https://files.example.com/pack.zip" => ["application/zip", "zip bytes"],
      "https://files.example.com/extended.zip" => ["application/zip", "extended zip bytes"],
      "https://files.example.com/cover.png" => ["image/png", image],
      "https://files.example.com/thumb.png" => ["image/png", image],
      "https://files.example.com/wide.png" => ["image/png", File.binread(Rails.root.join("spec/support/fixtures/lemons-640x362.png"))],
    }
  end
  let(:product_attributes) do
    {
      external_product_id: "Texture Pack",
      name: "Texture Pack",
      description: "<p>Forty textures.</p>",
      price: 1500,
      tags: ["textures"],
      files: [{ url: "https://files.example.com/pack.zip", display_name: "Pack" }],
      covers: [{ url: "https://files.example.com/cover.png" }],
      thumbnail_url: "https://files.example.com/thumb.png",
      variant_categories: [{ title: "License", variants: [{ name: "Standard" }, { name: "Commercial", price_difference_cents: 3000 }] }],
    }
  end

  def create_claimed_migration(products)
    normalized, error = PartnerMigration.normalize_products(products)
    raise error if error

    migration, _code = PartnerMigration.create_for!(oauth_application: partner_application, external_user_id: "ext-1", products: normalized)
    migration.update!(status: PartnerMigration::STATUS_CLAIMED, user: seller)
    migration
  end

  before do
    allow(SsrfFilter).to receive(:get) do |url, &block|
      content_type, body = remote_files[url.to_s]
      response = body ? Net::HTTPOK.new("1.1", "200", "") : Net::HTTPNotFound.new("1.1", "404", "")
      response["content-type"] = content_type
      allow(response).to receive(:read_body).and_yield(body.to_s)
      allow(response).to receive(:body).and_return(body.to_s)
      block&.call(response)
      response
    end
  end

  it "imports a Lemon Squeezy product from the download link that the API gives at that moment" do
    file_url = LemonSqueezy::Api.file_url(1001)
    stub_request(:get, file_url).with(headers: { "Authorization" => "Bearer ls-key" })
      .to_return(lemon_squeezy_response(data: { id: "1001", attributes: { name: "Icon Pack v2.zip", download_url: "https://files.example.com/pack.zip" } }))
    products, = PartnerMigration.normalize_products([{ external_product_id: "10", name: "Icon Pack", price: 300, customizable_price: true, files: [{ url: file_url, display_name: "Icon Pack v2" }] }])
    migration, = PartnerMigration.create_for!(oauth_application: PartnerMigration.lemon_squeezy_application, external_user_id: "77", products:)
    migration.update!(source_api_key: "ls-key")
    migration.claim!(seller, expected_code_digest: migration.code_digest)

    described_class.new.perform(migration.id)

    product = seller.links.sole
    expect(product).to have_attributes(name: "Icon Pack", price_cents: 300, customizable_price: true, draft: true)
    expect(product.product_files.alive.sole.url).to end_with("/original/Icon Pack v2.zip")
    expect(migration.reload).to have_attributes(status: PartnerMigration::STATUS_COMPLETED, source_api_key: nil)
  end

  describe "an itch.io import" do
    let(:page_url) { "https://maker.itch.io/project-1" }
    let(:migration) do
      products, = PartnerMigration.normalize_products([{ external_product_id: "1", name: "Forest Pack", price: 0, customizable_price: true }])
      PartnerMigration.create_self_serve!(oauth_application: PartnerMigration.itch_io_application, external_user_id: "55", products:, source_api_key: "itch-key").first.tap do
        _1.claim!(seller, expected_code_digest: _1.code_digest)
      end
    end

    before do
      allow_any_instance_of(ItchIo::Api).to receive(:sleep)
      stub_itch_io_account(games: [itch_io_game(1)])
      stub_itch_io("/games/1/uploads", { uploads: [{ id: 1, filename: "forest.zip" }, { id: 2, filename: "extra.zip" }] })
      stub_itch_io_download(1, "https://files.example.com/pack.zip")
      stub_itch_io_download(2, "https://files.example.com/extended.zip")
      remote_files[page_url] = ["text/html", itch_io_page(1, cover: "https://files.example.com/cover.png", screenshots: ["https://files.example.com/wide.png"], uploads: { "forest.zip" => nil, "extra.zip" => "$4.99 USD" })]
    end

    it "makes a draft with the page's text and images, and a version for the files that cost extra" do
      described_class.new.perform(migration.id)

      product = seller.links.sole
      expect(product).to have_attributes(name: "Forest Pack", description: "<p>Full text</p>", price_cents: 0, customizable_price: true, draft: true, purchase_disabled_at: be_present)
      expect(product.asset_previews.alive.count).to eq(2)
      expect(product.variant_categories.sole.variants.map { [_1.name, _1.price_difference_cents, _1.product_files.map(&:name_displayable)] }).to eq([["Standard", 0, ["forest"]], ["With extra", 499, ["forest", "extra"]]])
      expect(migration.reload).to have_attributes(status: PartnerMigration::STATUS_COMPLETED, source_api_key: nil, incomplete_products: [])
    end

    it "imports a project without the file and the image that cannot be downloaded, and says so" do
      remote_files.delete("https://files.example.com/extended.zip")
      remote_files.delete("https://files.example.com/wide.png")

      described_class.new.perform(migration.id)

      expect(seller.links.sole.product_files.alive.map(&:name_displayable)).to eq(["forest"])
      expect(seller.links.sole.variant_categories.sole.variants.map { _1.product_files.size }).to eq([1, 1])
      expect(migration.reload.status).to eq(PartnerMigration::STATUS_COMPLETED)
      expect(migration.incomplete_products).to eq([{ "name" => "Forest Pack", "reasons" => ['We could not download "extra". Add it to the draft yourself.', "We could not copy 1 image. Add it to the draft yourself."] }])
    end

    it "imports a project with no file that can be downloaded" do
      remote_files.delete("https://files.example.com/pack.zip")
      remote_files.delete("https://files.example.com/extended.zip")

      described_class.new.perform(migration.id)

      expect(seller.links.sole.product_files).to be_empty
      expect(migration.reload.incomplete_products.sole["reasons"].size).to eq(2)
    end

    it "fails the project, so the seller can run it again, when the key stops working" do
      stub_itch_io("/uploads/2/download", { errors: ["invalid key"] }, status: 403)

      described_class.new.perform(migration.id)

      expect(seller.links).to be_empty
      expect(migration.reload.failed_products.sole["reason"]).to include("no longer accepts the API key")
    end

    it "keeps the project for the retry when itch.io is down" do
      stub_itch_io("/uploads/1/download", "", status: 503)

      expect { described_class.new.perform(migration.id) }.to raise_error(PartnerMigration::RemoteFileTransfer::TemporaryError)
      expect(migration.reload).to have_attributes(status: PartnerMigration::STATUS_CLAIMED, results: nil, source_api_key: "itch-key")
    end

    it "keeps what was missing when the job stopped during the images" do
      migration.update!(results: { "0" => { "product_id" => "abc", "media_pending" => true, "notes" => ["Missing file."] } })

      described_class.new.perform(migration.id)

      expect(migration.reload.incomplete_products.sole["reasons"]).to eq(["Missing file.", "The import stopped while we copied the images. Check them in the draft."])
    end
  end

  it "imports each product as a draft with its variants, files, cover, and thumbnail" do
    migration = create_claimed_migration([product_attributes])

    described_class.new.perform(migration.id)

    product = seller.links.sole
    expect(product).to have_attributes(name: "Texture Pack", description: "<p>Forty textures.</p>", price_cents: 1500, draft: true, purchase_disabled_at: be_present)
    expect(product.alive?).to be(false)
    expect(product.tags.pluck(:name)).to eq(["textures"])
    expect(product.variant_categories.sole.title).to eq("License")
    expect(product.variant_categories.sole.variants.map { [_1.name, _1.price_difference_cents] }).to eq([["Standard", 0], ["Commercial", 3000]])
    product_file = product.alive_product_files.sole
    expect(product_file).to have_attributes(display_name: "Pack")
    expect(product_file.url).to start_with("#{S3_BASE_URL}attachments/#{seller.external_id}/")
    expect(product.has_product_level_rich_content?).to be(true)
    expect(product.alive_rich_contents.sole.description).to match([include("type" => "fileEmbed", "attrs" => include("id" => product_file.external_id))])
    expect(product.asset_previews.alive.count).to eq(1)
    expect(product.thumbnail).to be_present
    expect(migration.reload).to have_attributes(status: PartnerMigration::STATUS_COMPLETED, completed_at: be_present, results: { "0" => { "product_id" => product.external_id } })
    expect(PartnerMigrationNotificationJob).to have_enqueued_sidekiq_job(migration.id)
  end

  it "records when an attempt starts, so the resume scan can tell it from a job that waits in the queue" do
    migration = create_claimed_migration([product_attributes])
    allow(PartnerMigration::ProductImporter).to receive(:new).and_wrap_original do |original, **kwargs|
      expect(migration.reload.import_started_at).to be_within(1.minute).of(Time.current)
      original.call(**kwargs)
    end

    described_class.new.perform(migration.id)

    expect(seller.links.sole.name).to eq("Texture Pack")
  end

  it "imports the adult flag and the variant descriptions" do
    variants = [{ name: "Standard", description: "Personal and client work." }]
    migration = create_claimed_migration([product_attributes.merge(is_adult: true, variant_categories: [{ title: "License", variants: }])])

    described_class.new.perform(migration.id)

    product = seller.links.sole
    expect(product.is_adult?).to be(true)
    expect(product.variant_categories.sole.variants.sole.description).to eq("Personal and client work.")
  end

  it "gives each license its own files, and downloads a file that licenses share once" do
    variants = [
      { name: "Standard" },
      { name: "Extended", price_difference_cents: 3000, files: [{ url: "https://files.example.com/pack.zip" }, { url: "https://files.example.com/extended.zip", display_name: "Extended" }] },
    ]
    migration = create_claimed_migration([product_attributes.merge(variant_categories: [{ title: "License", variants: }])])

    described_class.new.perform(migration.id)

    product = seller.links.sole
    expect(product.alive_product_files.map(&:display_name)).to contain_exactly("Pack", "Extended")
    expect(SsrfFilter).to have_received(:get).with("https://files.example.com/pack.zip", any_args).once
    expect(product.has_product_level_rich_content?).to be(false)
    standard, extended = product.variant_categories.sole.variants.sort_by(&:price_difference_cents)
    embedded_names = ->(variant) { variant.alive_rich_contents.sole.embedded_product_file_ids_in_order.map { ProductFile.find(_1).display_name } }
    expect(embedded_names.call(standard)).to eq(["Pack"])
    expect(embedded_names.call(extended)).to eq(["Pack", "Extended"])
    expect(extended.product_files.map(&:display_name)).to contain_exactly("Pack", "Extended")
    delivered_names = ->(variant) { create(:url_redirect, purchase: create(:purchase, link: product, variant_attributes: [variant])).alive_product_files.map(&:display_name) }
    expect(delivered_names.call(standard)).to eq(["Pack"])
    expect(delivered_names.call(extended)).to eq(["Pack", "Extended"])
  end

  it "gives buyers a license key after the files when the product has license keys" do
    migration = create_claimed_migration([product_attributes.merge(license_keys: true, variant_categories: [])])

    described_class.new.perform(migration.id)

    product = seller.links.sole
    expect(product.alive_rich_contents.sole.description.pluck("type")).to eq(["fileEmbed", "licenseKey"])
    expect(product).to be_is_licensed
    expect(create(:free_purchase, link: product, seller:).tap(&:create_license!).license_key).to be_present
  end

  it "gives a license key only to buyers of the versions that have one" do
    versions = [{ name: "Trial" }, { name: "Pro", license_keys: true }]
    migration = create_claimed_migration([product_attributes.merge(files: [], variant_categories: [{ title: "Version", variants: versions }])])

    described_class.new.perform(migration.id)

    product = seller.links.sole
    trial, pro = product.variant_categories.sole.variants.sort_by(&:id)
    license_key = ->(version) { create(:free_purchase, link: product, seller:, variant_attributes: [version]).tap(&:create_license!).license_key }
    expect(license_key.call(trial)).to be_nil
    expect(license_key.call(pro)).to be_present
  end

  it "gives a version without files no content page when no version has license keys" do
    versions = [{ name: "Trial", files: [] }, { name: "Pro", files: [{ url: "https://files.example.com/pack.zip" }] }]
    migration = create_claimed_migration([product_attributes.merge(files: [], variant_categories: [{ title: "Version", variants: versions }])])

    described_class.new.perform(migration.id)

    trial, pro = seller.links.sole.variant_categories.sole.variants.sort_by(&:id)
    expect(trial.alive_rich_contents).to be_empty
    expect(pro.alive_rich_contents.sole.description.pluck("type")).to eq(["fileEmbed"])
  end

  it "records a product that cannot be imported and continues with the others" do
    migration = create_claimed_migration([
                                           product_attributes.merge(external_product_id: "Missing file", name: "Missing file", files: [{ url: "https://files.example.com/missing.zip" }]),
                                           { external_product_id: "Brush Set", name: "Brush Set", price: 500 },
                                         ])

    described_class.new.perform(migration.id)

    expect(seller.links.pluck(:name)).to eq(["Brush Set"])
    expect(migration.reload.results).to eq(
      "0" => { "error" => "The file download failed with HTTP 404." },
      "1" => { "product_id" => seller.links.sole.external_id },
    )
    expect(migration.status).to eq(PartnerMigration::STATUS_FAILED)
  end

  it "records a product with an adult keyword in its name without downloading its files" do
    # The file URL does not exist, so a download would report its own error instead of this one.
    migration = create_claimed_migration([product_attributes.merge(external_product_id: "NSFW Pack", name: "NSFW Pack", files: [{ url: "https://files.example.com/nsfw-pack.zip" }])])

    described_class.new.perform(migration.id)

    expect(migration.reload.results).to eq("0" => { "error" => "Validation failed: Adult keywords are not allowed" })
    expect(seller.links).to be_empty
    expect(SsrfFilter).not_to have_received(:get)
  end

  it "records a product priced above the unverified maximum without downloading its files" do
    migration = create_claimed_migration([product_attributes.merge(price: 600_000)])

    described_class.new.perform(migration.id)

    expect(migration.reload.results).to eq("0" => { "error" => "Validation failed: Sorry, we don't support pricing products above $5,000." })
    expect(seller.links).to be_empty
    expect(SsrfFilter).not_to have_received(:get)
  end

  it "imports a catalog above the daily editor quota", :enforce_product_creation_limit do
    migration = create_claimed_migration(Array.new(11) { |index| { external_product_id: "Asset #{index}", name: "Asset #{index}", price: 500 } })

    described_class.new.perform(migration.id)

    expect(seller.links.count).to eq(11)
    expect(migration.reload).to have_attributes(status: PartnerMigration::STATUS_COMPLETED)
    expect(migration.results.values).to all(include("product_id"))
  end

  it "keeps the product and returns a warning when a cover cannot be imported" do
    migration = create_claimed_migration([product_attributes.merge(covers: [{ url: "https://files.example.com/missing.png" }])])

    described_class.new.perform(migration.id)

    product = seller.links.sole
    expect(product.asset_previews.alive.count).to eq(0)
    expect(migration.reload.results["0"]).to include("product_id" => product.external_id, "warnings" => [a_string_starting_with("Cover https://files.example.com/missing.png was not imported")])
  end

  it "rejects a cover larger than the cover size limit" do
    stub_const("AssetPreview::MAX_IMAGE_FILE_SIZE", 10)
    migration = create_claimed_migration([product_attributes])

    described_class.new.perform(migration.id)

    expect(seller.links.sole.asset_previews.alive.count).to eq(0)
    expect(migration.reload.results["0"]["warnings"]).to include(a_string_starting_with("Cover https://files.example.com/cover.png was not imported: The file is larger than"))
  end

  it "deletes the uploaded cover and thumbnail when their analysis fails" do
    allow_any_instance_of(ActiveStorage::Attached::One).to receive(:analyze).and_raise(Aws::S3::Errors::ServiceError.new(nil, "S3 is down"))
    allow_any_instance_of(AssetPreview).to receive(:analyze_file).and_raise(Aws::S3::Errors::ServiceError.new(nil, "S3 is down"))
    migration = create_claimed_migration([product_attributes.merge(files: [])])

    expect { described_class.new.perform(migration.id) }.not_to change { ActiveStorage::Blob.count }

    expect(migration.reload.results["0"]["warnings"].size).to eq(2)
  end

  it "stops a thumbnail download that runs past the time limit" do
    stub_const("PartnerMigration::RemoteFileTransfer::MAX_DOWNLOAD_DURATION", -1.second)
    migration = create_claimed_migration([product_attributes.merge(files: [], covers: [])])

    described_class.new.perform(migration.id)

    expect(seller.links.sole.thumbnail).to be_nil
    expect(migration.reload.results["0"]["warnings"]).to include(a_string_matching(/\AThumbnail .* was not imported: The file download took longer than/))
  end

  it "touches the migration around each transfer" do
    migration = create_claimed_migration([product_attributes.merge(files: [{ url: "https://files.example.com/pack.zip" }, { url: "https://files.example.com/extended.zip" }])])
    touches = 0
    allow_any_instance_of(PartnerMigration).to receive(:touch).and_wrap_original { |original, *args| touches += 1; original.call(*args) }

    described_class.new.perform(migration.id)

    # Once for the product, before and after each of 2 files, then before 1 cover and 1 thumbnail.
    expect(touches).to eq(7)
  end

  it "sets the profile picture of an account that the import created" do
    migration = create_claimed_migration([{ external_product_id: "Brush Set", name: "Brush Set", price: 500 }])
    migration.update!(account_created: true, profile: { "avatar_url" => "https://files.example.com/wide.png" })

    described_class.new.perform(migration.id)

    expect(seller.reload.avatar).to be_attached
  end

  it "imports the products when the profile picture fails with an unexpected error" do
    migration = create_claimed_migration([{ external_product_id: "Brush Set", name: "Brush Set", price: 500 }])
    migration.update!(account_created: true, profile: { "avatar_url" => "https://files.example.com/wide.png" })
    allow(ActiveStorage::Blob).to receive(:create_and_upload!).and_raise(ActiveStorage::IntegrityError)

    described_class.new.perform(migration.id)

    expect(migration.reload.status).to eq(PartnerMigration::STATUS_COMPLETED)
    expect(seller.links.sole.name).to eq("Brush Set")
    expect(seller.reload.avatar).not_to be_attached
  end

  it "tries the profile picture only on the first run, so retries do not download it again" do
    migration = create_claimed_migration([{ external_product_id: "Brush Set", name: "Brush Set", price: 500 }, { external_product_id: "Texture Pack", name: "Texture Pack", price: 500 }])
    migration.update!(account_created: true, profile: { "avatar_url" => "https://files.example.com/wide.png" }, results: { "0" => { "product_id" => "saved" } })

    described_class.new.perform(migration.id)

    expect(seller.reload.avatar).not_to be_attached
    expect(seller.links.sole.name).to eq("Texture Pack")
  end

  it "keeps a profile picture that the seller sets while the partner's picture downloads" do
    migration = create_claimed_migration([{ external_product_id: "Brush Set", name: "Brush Set", price: 500 }])
    migration.update!(account_created: true, profile: { "avatar_url" => "https://files.example.com/wide.png" })
    seller_picture_set = false
    allow(Marcel::MimeType).to receive(:for).and_wrap_original do |original, *args, **kwargs|
      unless seller_picture_set
        seller_picture_set = true
        User.find(seller.id).avatar.attach(io: StringIO.new(image), filename: "mine.png", content_type: "image/png")
      end
      original.call(*args, **kwargs)
    end

    described_class.new.perform(migration.id)

    expect(ActiveStorage::Attachment.where(record: seller, name: "avatar").map { _1.blob.filename.to_s }).to eq(["mine.png"])
  end

  it "keeps the profile picture of an existing account" do
    migration = create_claimed_migration([{ external_product_id: "Brush Set", name: "Brush Set", price: 500 }])
    migration.update!(profile: { "avatar_url" => "https://files.example.com/wide.png" })

    described_class.new.perform(migration.id)

    expect(seller.reload.avatar).not_to be_attached
  end

  it "lets Sidekiq retry a temporary download failure" do
    remote_files["https://files.example.com/pack.zip"] = nil
    allow(SsrfFilter).to receive(:get).and_wrap_original do |original, url, &block|
      next original.call(url, &block) unless url.to_s == "https://files.example.com/pack.zip"

      Net::HTTPServiceUnavailable.new("1.1", "503", "")
    end
    migration = create_claimed_migration([product_attributes])

    expect { described_class.new.perform(migration.id) }.to raise_error(PartnerMigration::RemoteFileTransfer::TemporaryError)

    expect(seller.links).to be_empty
    expect(migration.reload.results).to be_nil
    expect(PartnerMigrationNotificationJob.jobs).to be_empty
  end

  it "imports the other products before letting Sidekiq retry a temporary failure" do
    allow(SsrfFilter).to receive(:get).and_wrap_original do |original, url, &block|
      next original.call(url, &block) unless url.to_s == "https://files.example.com/pack.zip"

      Net::HTTPServiceUnavailable.new("1.1", "503", "")
    end
    migration = create_claimed_migration([product_attributes, { external_product_id: "Brush Set", name: "Brush Set", price: 500 }])

    expect { described_class.new.perform(migration.id) }.to raise_error(PartnerMigration::RemoteFileTransfer::TemporaryError)

    brush_set = seller.links.sole
    expect(brush_set.name).to eq("Brush Set")
    expect(migration.reload).to have_attributes(status: PartnerMigration::STATUS_CLAIMED, results: { "1" => { "product_id" => brush_set.external_id } })
  end

  it "imports tags that differ only in case once" do
    migration = create_claimed_migration([{ external_product_id: "Brush Set", name: "Brush Set", price: 500, tags: ["Art", "art"] }])

    described_class.new.perform(migration.id)

    expect(seller.links.sole.tags.pluck(:name)).to eq(["art"])
  end

  it "imports tags that the tags table treats as the same name once" do
    migration = create_claimed_migration([{ external_product_id: "Brush Set", name: "Brush Set", price: 500, tags: ["café", "cafe"] }])

    described_class.new.perform(migration.id)

    expect(seller.links.sole.tags.pluck(:name)).to eq(["café"])
  end

  it "lets Sidekiq retry a failed DNS lookup" do
    allow(SsrfFilter).to receive(:get).and_raise(SsrfFilter::UnresolvedHostname)
    migration = create_claimed_migration([product_attributes])

    expect { described_class.new.perform(migration.id) }.to raise_error(SsrfFilter::UnresolvedHostname)
    expect(migration.reload.results).to be_nil
  end

  it "records the product before its media, so a retry does not create it again" do
    allow_any_instance_of(PartnerMigration::ProductImporter).to receive(:attach_media).and_raise(Timeout::Error)
    migration = create_claimed_migration([product_attributes])

    expect { described_class.new.perform(migration.id) }.to raise_error(Timeout::Error)
    product_id = seller.links.sole.external_id
    expect(migration.reload.results).to eq("0" => { "product_id" => product_id, "media_pending" => true })

    described_class.new.perform(migration.id)

    expect(seller.links.count).to eq(1)
    expect(migration.reload.status).to eq(PartnerMigration::STATUS_COMPLETED)
    expect(migration.results).to eq("0" => { "product_id" => product_id, "warnings" => ["The import stopped before the covers and thumbnail were added."] })
  end

  it "does not import into an account that was closed before the job ran" do
    migration = create_claimed_migration([product_attributes])
    seller.update_columns(deleted_at: Time.current)

    described_class.new.perform(migration.id)

    expect(migration.reload).to have_attributes(status: PartnerMigration::STATUS_FAILED, failure_reason: PartnerMigration::INACTIVE_ACCOUNT_MESSAGE)
    expect(Link.where(user_id: seller.id)).to be_empty
  end

  it "stops, and deletes the downloaded files, when the account closes during a download" do
    migration = create_claimed_migration([product_attributes, product_attributes.merge(external_product_id: "Brush Set", name: "Brush Set")])
    allow_any_instance_of(PartnerMigration::ProductImporter).to receive(:download_files).and_wrap_original do |original, *args|
      original.call(*args).tap { seller.update_columns(user_risk_state: "suspended_for_fraud") }
    end

    described_class.new.perform(migration.id)

    expect(migration.reload).to have_attributes(status: PartnerMigration::STATUS_FAILED, failure_reason: PartnerMigration::INACTIVE_ACCOUNT_MESSAGE, results: nil)
    expect(Link.where(user_id: seller.id)).to be_empty
    expect(Aws::S3::Resource.new.bucket(S3_BUCKET).objects(prefix: "attachments/#{seller.external_id}/").count).to eq(0)
  end

  it "skips a product that another run saved while this run downloaded it, and deletes this run's files" do
    migration = create_claimed_migration([product_attributes])
    allow_any_instance_of(PartnerMigration::ProductImporter).to receive(:download_files).and_wrap_original do |original, *args|
      original.call(*args).tap { PartnerMigration.where(id: migration.id).update_all(results: { "0" => { "product_id" => "saved-by-another-run" } }) }
    end

    described_class.new.perform(migration.id)

    expect(Link.where(user_id: seller.id)).to be_empty
    expect(migration.reload.results).to eq("0" => { "product_id" => "saved-by-another-run" })
    expect(Aws::S3::Resource.new.bucket(S3_BUCKET).objects(prefix: "attachments/#{seller.external_id}/").count).to eq(0)
  end

  it "keeps a product that an overlapping run saved when this run's download fails" do
    migration = create_claimed_migration([product_attributes.merge(files: [{ url: "https://files.example.com/missing.zip" }])])
    allow_any_instance_of(PartnerMigration::ProductImporter).to receive(:download_files).and_wrap_original do |original, *args|
      PartnerMigration.where(id: migration.id).update_all(results: { "0" => { "product_id" => "saved-by-another-run" } })
      original.call(*args)
    end
    allow_any_instance_of(described_class).to receive(:product_recorded?).and_return(false)

    described_class.new.perform(migration.id)

    expect(migration.reload.results).to eq("0" => { "product_id" => "saved-by-another-run" })
  end

  it "keeps the results that an overlapping run recorded" do
    migration = create_claimed_migration([product_attributes, product_attributes.merge(external_product_id: "Brush Set", name: "Brush Set")])
    other_result = { "product_id" => "saved-by-another-run" }
    allow_any_instance_of(PartnerMigration::ProductImporter).to receive(:attach_media).and_wrap_original do |original, *args|
      PartnerMigration.where(id: migration.id).update_all(results: PartnerMigration.find(migration.id).results.merge("1" => other_result))
      original.call(*args)
    end

    described_class.new.perform(migration.id)

    expect(migration.reload.results["1"]).to eq(other_result)
    expect(migration.results["0"]).to include("product_id" => Link.where(user_id: seller.id).sole.external_id)
  end

  it "keeps the media result that an overlapping run recorded instead of reporting the media as stopped" do
    migration = create_claimed_migration([product_attributes.merge(files: [], covers: [], thumbnail_url: nil)])
    migration.update!(results: { "0" => { "product_id" => "saved-product", "media_pending" => true } })
    finished = { "product_id" => "saved-product", "warnings" => ["Cover could not be imported."] }
    allow_any_instance_of(described_class).to receive(:record_result).and_wrap_original do |original, *args, **options|
      PartnerMigration.where(id: migration.id).update_all(results: { "0" => finished })
      original.call(*args, **options)
    end

    described_class.new.perform(migration.id)

    expect(migration.reload.results).to eq("0" => finished)
  end

  it "deletes the files it uploaded when a later file fails" do
    deny_s3_deletes_except_by_s3_deleter
    migration = create_claimed_migration([product_attributes.merge(files: [{ url: "https://files.example.com/pack.zip" }, { url: "https://files.example.com/missing.zip" }])])

    described_class.new.perform(migration.id)

    expect(migration.reload.results["0"]).to eq("error" => "The file download failed with HTTP 404.")
    expect(Aws::S3::Resource.new.bucket(S3_BUCKET).objects(prefix: "attachments/#{seller.external_id}/").count).to eq(0)
  end

  it "deletes the files it uploaded when the product cannot be created" do
    deny_s3_deletes_except_by_s3_deleter
    allow_any_instance_of(PartnerMigration::ProductImporter).to receive(:create_product!).and_raise(Link::LinkInvalid, "Invalid product")
    migration = create_claimed_migration([product_attributes])

    described_class.new.perform(migration.id)

    expect(migration.reload.results["0"]).to eq("error" => "Invalid product")
    expect(Aws::S3::Resource.new.bucket(S3_BUCKET).objects(prefix: "attachments/#{seller.external_id}/").count).to eq(0)
  end

  it "reports the uploaded files that S3 refuses to delete" do
    refusing_client = Aws::S3::Client.new(stub_responses: { delete_objects: { errors: [{ key: "attachments/refused", code: "AccessDenied", message: "Access Denied" }] } })
    allow(S3Deleter).to receive(:client).and_return(refusing_client)
    allow(ErrorNotifier).to receive(:notify)
    allow_any_instance_of(PartnerMigration::ProductImporter).to receive(:create_product!).and_raise(Link::LinkInvalid, "Invalid product")
    migration = create_claimed_migration([product_attributes])

    described_class.new.perform(migration.id)

    expect(migration.reload.results["0"]).to eq("error" => "Invalid product")
    expect(ErrorNotifier).to have_received(:notify).with(an_instance_of(S3Deleter::Error), partner_migration_s3_keys: [a_string_starting_with("attachments/#{seller.external_id}/")])
  end

  it "deletes a thumbnail upload that fails validation" do
    migration = create_claimed_migration([product_attributes.merge(thumbnail_url: "https://files.example.com/wide.png")])

    described_class.new.perform(migration.id)

    expect(migration.reload.results["0"]["warnings"]).to include(a_string_starting_with("Thumbnail https://files.example.com/wide.png was not imported"))
    expect(ActiveStorage::Blob.where(filename: "wide.png")).to be_empty
  end

  it "keeps the files of a saved product when an after_commit callback raises" do
    raised = false
    allow(ActiveRecord::Base).to receive(:transaction).and_wrap_original do |original, *args, **kwargs, &block|
      result = original.call(*args, **kwargs, &block)
      if result.is_a?(Link) && !raised
        raised = true
        raise ActiveRecord::RecordInvalid
      end
      result
    end
    migration = create_claimed_migration([product_attributes])

    expect { described_class.new.perform(migration.id) }.to raise_error(ActiveRecord::RecordInvalid)

    product = seller.links.sole
    expect(migration.reload.results["0"]).to eq("product_id" => product.external_id, "media_pending" => true)
    expect(Aws::S3::Resource.new.bucket(S3_BUCKET).objects(prefix: "attachments/#{seller.external_id}/").count).to eq(1)
  end

  it "skips products that a previous attempt imported" do
    migration = create_claimed_migration([{ external_product_id: "Brush Set", name: "Brush Set", price: 500 }, { external_product_id: "Texture Pack", name: "Texture Pack", price: 1500 }])
    migration.update!(results: { "0" => { "product_id" => "already-imported" } })

    described_class.new.perform(migration.id)

    expect(seller.links.pluck(:name)).to eq(["Texture Pack"])
    expect(migration.reload.results.keys).to eq(["0", "1"])
  end

  it "does nothing for a migration that is not claimed" do
    migration = create_claimed_migration([{ external_product_id: "Brush Set", name: "Brush Set", price: 500 }])
    migration.update!(status: PartnerMigration::STATUS_PENDING)

    described_class.new.perform(migration.id)

    expect(seller.links).to be_empty
  end

  it "marks the migration as failed and reports it to Sentry when retries run out" do
    migration = create_claimed_migration([{ external_product_id: "Brush Set", name: "Brush Set", price: 500 }])
    error = StandardError.new("Network down")
    expect(ErrorNotifier).to receive(:notify).with(error, partner_migration_id: migration.id)

    described_class.sidekiq_retries_exhausted_block.call({ "args" => [migration.id] }, error)

    expect(migration.reload).to have_attributes(status: PartnerMigration::STATUS_FAILED, completed_at: be_present, failure_reason: "Network down")
    expect(PartnerMigrationNotificationJob).to have_enqueued_sidekiq_job(migration.id)
  end

  it "retries a failed notification enqueue without importing products again" do
    migration = create_claimed_migration([{ external_product_id: "Brush Set", name: "Brush Set", price: 500 }])
    allow(PartnerMigrationNotificationJob).to receive(:perform_async).and_raise(Redis::BaseError, "Redis unavailable")

    expect { described_class.new.perform(migration.id) }.to raise_error(Redis::BaseError)
    expect(migration.reload.status).to eq(PartnerMigration::STATUS_COMPLETED)
    allow(PartnerMigrationNotificationJob).to receive(:perform_async).and_call_original

    expect { described_class.new.perform(migration.id) }.not_to change { seller.links.count }
    expect(PartnerMigrationNotificationJob).to have_enqueued_sidekiq_job(migration.id)
  end

  it "keeps a completed import when notification enqueues exhaust their retries" do
    migration = create_claimed_migration([{ external_product_id: "Brush Set", name: "Brush Set", price: 500 }])
    migration.update!(status: PartnerMigration::STATUS_COMPLETED, completed_at: Time.current)
    expect(ErrorNotifier).not_to receive(:notify)

    described_class.sidekiq_retries_exhausted_block.call({ "args" => [migration.id] }, StandardError.new("Redis unavailable"))

    expect(migration.reload).to have_attributes(status: PartnerMigration::STATUS_COMPLETED, failure_reason: nil)
    expect(PartnerMigrationNotificationJob).to have_enqueued_sidekiq_job(migration.id)
  end
end
