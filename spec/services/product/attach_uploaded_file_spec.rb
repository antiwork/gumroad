# frozen_string_literal: true

require "spec_helper"

# What buyers read once a file is on the pages is covered through the MCP tool, in
# spec/requests/mcp_server_files_spec.rb.
describe Product::AttachUploadedFile do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }
  let(:upload_url) { "#{S3_BASE_URL}attachments/#{seller.external_id}/#{SecureRandom.hex}/original/everything.zip" }

  def attach
    described_class.new(product, url: upload_url, display_name: "Everything", size: 9.gigabytes).perform
  end

  it "adds the file after the ones the product already has" do
    existing = [1, 4].map { |position| create(:product_file, link: product, url: "#{S3_BASE_URL}specs/vol-#{position}.zip", position:) }

    file = attach

    expect(file).to have_attributes(link: product, url: upload_url, display_name: "Everything", size: 9.gigabytes, position: 5)
    expect(Link.find(product.id).alive_product_files).to eq([*existing, file])
  end

  it "saves when the content changed, which orders the buyers' libraries" do
    product.update_columns(content_updated_at: 1.month.ago)

    attach

    expect(product.reload.content_updated_at).to be_within(1.minute).of(Time.current)
  end

  it "adds the file to a product that fails an unrelated validation" do
    product.update_columns(name: "")
    expect(product.reload).not_to be_valid

    expect(attach).to be_persisted
  end

  it "adds the same upload only once" do
    file = attach

    expect(attach).to eq(file)
    expect(ProductFile.where(link_id: product.id)).to eq([file])
  end

  it "adds the same upload only once when storage has its name in another Unicode form" do
    sent_key = "attachments/#{seller.external_id}/#{SecureRandom.hex}/original/m\u00FAsica.zip"
    stored_file = create(:product_file, link: product, url: "#{S3_BASE_URL}#{sent_key.unicode_normalize(:nfd)}")
    # The local storage finds a key under either form, S3 only under the exact one.
    allow(Aws::S3::Resource).to receive_message_chain(:new, :bucket, :object, :exists?).and_return(false)
    allow(S3KeyUnicodeNormalization).to receive(:existing_variant).with(sent_key).and_return(stored_file.s3_key)

    file = described_class.new(product, url: "#{S3_BASE_URL}#{sent_key}", display_name: "M\u00FAsica", size: 9.gigabytes).perform

    expect(file).to eq(stored_file)
    expect(ProductFile.where(link_id: product.id)).to eq([stored_file])
  end

  it "keeps a file with the same bytes as the new one" do
    allow_any_instance_of(ProductFile).to receive(:s3_object).and_return(double(etag: "same-bytes"))
    existing = create(:product_file, link: product, url: "#{S3_BASE_URL}specs/vol-1.zip", display_name: "Volume 1", size: 9.gigabytes)

    file = attach

    expect(file).not_to eq(existing)
    expect(existing.reload).to have_attributes(url: "#{S3_BASE_URL}specs/vol-1.zip", display_name: "Volume 1")
    expect(existing).to be_alive
  end

  it "puts the file at the end of the first page when the product has pages" do
    listed = create(:product_file, link: product, url: "#{S3_BASE_URL}specs/vol-1.zip")
    embed = { "type" => "fileEmbed", "attrs" => { "id" => listed.external_id, "uid" => SecureRandom.uuid } }
    later_page = create(:rich_content, entity: product, position: 1, description: [{ "type" => "paragraph" }])
    first_page = create(:rich_content, entity: product, position: 0, description: [embed])

    file = attach

    expect(first_page.reload.description).to match([embed, hash_including("type" => "fileEmbed", "attrs" => hash_including("id" => file.external_id))])
    expect(later_page.reload.description).to eq([{ "type" => "paragraph" }])
  end

  it "keeps neither the file nor the page change when a page cannot be saved" do
    page = create(:rich_content, entity: product, description: [{ "type" => "paragraph" }])
    allow_any_instance_of(RichContent).to receive(:update!).and_raise(ActiveRecord::RecordInvalid.new(page))

    expect { attach }.to raise_error(ActiveRecord::RecordInvalid)

    expect(ProductFile.where(link_id: product.id)).to be_empty
  end
end
