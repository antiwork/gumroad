# frozen_string_literal: true

require "spec_helper"

describe PublicMediaUsageService do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }

  def media_file(display_name)
    file = create(:public_file, seller:, resource: seller, display_name:)
    file.file.attach(
      io: File.open(Rails.root.join("spec/support/fixtures/smilie.png")),
      filename: "smilie.png",
      content_type: "image/png",
    )
    file
  end

  def url_of(public_file)
    "https://public-files.gumroad.com/#{public_file.file.blob.key}"
  end

  def referenced(*files)
    described_class.new(seller:, public_files: files).referenced_ids
  end

  it "reports nothing when no text references the files" do
    file = media_file("Lonely")
    product.update!(description: "No images here")

    expect(referenced(file)).to be_empty
  end

  it "finds a file in the seller's profile page custom HTML" do
    file = media_file("Hero")
    seller.update!(custom_html: %(<img src="#{url_of(file)}">))

    expect(referenced(file)).to eq(Set[file.id])
  end

  it "marks every media record using a shared blob as referenced" do
    file = media_file("Original")
    duplicate = create(:public_file, seller:, resource: seller, display_name: "Duplicate")
    duplicate.file.attach(file.file.blob)
    seller.update!(custom_html: %(<img src="#{url_of(file)}">))

    expect(referenced(file, duplicate)).to eq(Set[file.id, duplicate.id])
  end

  it "finds a file in a product page, a product description, rich content, a variant's rich content, a post and a profile section" do
    on_page = media_file("Page")
    in_description = media_file("Description")
    in_content = media_file("Content")
    in_variant = media_file("Variant")
    in_post = media_file("Post")
    in_section = media_file("Section")
    unused = media_file("Unused")

    product.update!(custom_html: %(<img src="#{url_of(on_page)}">), description: %(<p><img src="#{url_of(in_description)}"></p>))
    create(:rich_content, entity: product, description: [{ "type" => "image", "attrs" => { "src" => url_of(in_content) } }])
    variant = create(:variant, variant_category: create(:variant_category, link: product))
    create(:rich_content, entity: variant, description: [{ "type" => "image", "attrs" => { "src" => url_of(in_variant) } }])
    create(:installment, seller:, link: product, message: %(<img src="#{url_of(in_post)}">))
    create(:seller_profile_rich_text_section, seller:, text: { "type" => "doc", "content" => [{ "type" => "image", "attrs" => { "src" => url_of(in_section) } }] })

    expect(referenced(on_page, in_description, in_content, in_variant, in_post, in_section, unused))
      .to eq(Set[on_page.id, in_description.id, in_content.id, in_variant.id, in_post.id, in_section.id])
  end

  it "finds a file linked only from a published post's button" do
    preview = media_file("Preview")
    create(:published_installment, seller:, link: product, call_to_action_text: "View preview", call_to_action_url: url_of(preview))

    expect(referenced(preview)).to eq(Set[preview.id])
  end

  it "checks legacy drafts through the seller's products, including deleted products" do
    preview = media_file("Preview")
    other = media_file("Other")
    create(:product_installment, seller: nil, link: product, message: %(<img src="#{url_of(preview)}">))
    create(:product_installment, seller: nil, link: create(:product), message: %(<img src="#{url_of(other)}">))
    product.mark_deleted!

    expect(referenced(preview, other)).to eq(Set[preview.id])
  end

  it "does not look at another seller's pages" do
    file = media_file("Mine")
    create(:user).update!(custom_html: %(<img src="#{url_of(file)}">))

    expect(referenced(file)).to be_empty
  end
end
