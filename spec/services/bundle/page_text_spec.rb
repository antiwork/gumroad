# frozen_string_literal: true

require "spec_helper"

describe Bundle::PageText do
  let(:seller) { create(:user) }
  let(:bundle) { create(:product, :bundle, user: seller) }

  def page(description, **attributes) = create(:product_rich_content, entity: bundle, description:, **attributes)
  def paragraph(text) = { "type" => "paragraph", "content" => [{ "type" => "text", "text" => text }] }
  def file_embed(file) = { "type" => "fileEmbed", "attrs" => { "id" => file.external_id, "uid" => SecureRandom.uuid } }
  def list(*nodes) = { "type" => "bulletList", "content" => nodes.map { { "type" => "listItem", "content" => [_1] } } }

  def document = described_class.new(Link.find(bundle.id)).document
  def remove! = described_class.new(Link.find(bundle.id)).remove!
  def pages = bundle.reload.alive_rich_contents.map { [_1.title, _1.description] }
  def files_buyers_get = build(:url_redirect, purchase: nil, link: Link.find(bundle.id)).alive_product_files.to_a

  describe "#document" do
    it "joins the text of all pages, without their files and posts" do
      file = create(:product_file, link: bundle)
      group = { "type" => "fileEmbedGroup", "attrs" => { "name" => "Folder", "uid" => "1" }, "content" => [file_embed(file)] }
      page([paragraph("Print at 300 dpi.")], title: "Printing tips", position: 1)
      page([paragraph("Hello!"), file_embed(file), group, list(paragraph("Read me"), file_embed(file)), { "type" => "posts" }], position: 0)

      expect(document).to eq(
        type: "doc",
        content: [
          paragraph("Hello!"),
          list(paragraph("Read me")),
          { "type" => "heading", "attrs" => { "level" => 2 }, "content" => [{ "type" => "text", "text" => "Printing tips" }] },
          paragraph("Print at 300 dpi."),
        ]
      )
    end

    it "is nil when the pages hold nothing else" do
      page([file_embed(create(:product_file, link: bundle)), { "type" => "posts" }, { "type" => "paragraph" }])

      expect(document).to be_nil
    end
  end

  describe "#remove!" do
    it "leaves one page with the files and posts that the pages showed" do
      shown, listed, _never_shown = create_list(:product_file, 3, link: bundle)
      page([paragraph("Hello!"), file_embed(shown), { "type" => "posts" }], title: "Start here", position: 0)
      page([list(paragraph("Read me"), file_embed(listed)), file_embed(shown)], title: "More", position: 1)

      expect { remove! }.not_to change { files_buyers_get }.from([shown, listed])

      expect(pages).to match([[nil, [hash_including("type" => "fileEmbed"), { "type" => "posts" }, hash_including("type" => "fileEmbed")]]])
      expect(document).to be_nil
    end

    it "keeps a file that was added to the page after the bundle was loaded" do
      first, added = create_list(:product_file, 2, link: bundle)
      saved_page = page([paragraph("Hello!"), file_embed(first)])
      loaded = Link.find(bundle.id)
      loaded.alive_rich_contents.load
      saved_page.update!(description: [paragraph("Hello!"), file_embed(first), file_embed(added)])

      described_class.new(loaded).remove!

      expect(files_buyers_get).to eq([first, added])
    end

    it "removes the pages when they show no file, because buyers get every file then" do
      files = create_list(:product_file, 2, link: bundle)
      page([paragraph("Hello!")], title: "Start here")

      expect { remove! }.not_to change { files_buyers_get }.from(files)

      expect(pages).to be_empty
    end

    {
      "a deleted file" => -> { create(:product_file, link: bundle, deleted_at: Time.current) },
      "a file of another product" => -> { create(:product_file, link: create(:product, user: seller)) },
    }.each do |description, file|
      it "gives buyers no new file when the page only shows #{description}" do
        create(:product_file, link: bundle)
        page([paragraph("Hello!")])
        RichContent.last.update_columns(description: [paragraph("Hello!"), file_embed(instance_exec(&file))])

        expect { remove! }.not_to change { files_buyers_get }.from([])

        expect(document).to be_nil
      end
    end

    it "stops what the text offered: a license key, a form field and an upsell" do
      field = create(:custom_field, seller:, products: [bundle], is_post_purchase: true)
      upsell = create(:upsell, seller:, cross_sell: true, is_content_upsell: true)
      page([
             { "type" => "licenseKey" },
             { "type" => "shortAnswer", "attrs" => { "id" => field.external_id, "label" => field.name } },
             { "type" => "upsellCard", "attrs" => { "id" => upsell.external_id, "productId" => upsell.product.external_id } },
           ])
      bundle.update!(is_licensed: true, is_multiseat_license: true)

      remove!

      expect(bundle.reload).to have_attributes(is_licensed?: false, is_multiseat_license?: false, custom_fields: [])
      expect(upsell.reload).to be_deleted
    end
  end
end
