# frozen_string_literal: true

require "spec_helper"

# A save only drops stale archives inside its transaction; folder ZIPs are built when a buyer
# or the seller asks for one, never as part of the save.
describe LinksController, type: :controller do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }

  before { sign_in seller }

  def folder_group(name, files)
    {
      "type" => "fileEmbedGroup",
      "attrs" => { "name" => name, "uid" => SecureRandom.uuid },
      "content" => files.map { |f| { "type" => "fileEmbed", "attrs" => { "id" => f.external_id, "uid" => SecureRandom.uuid } } },
    }
  end

  let(:files) { 4.times.map { |i| create(:product_file, link: product, display_name: "File #{i}") } }
  let(:pages) do
    product.product_files = files
    product.save!
    [
      create(:rich_content, entity: product, title: "Page 1", description: [folder_group("One", files[0, 2])]),
      create(:rich_content, entity: product, title: "Page 2", description: [folder_group("Two", files[2, 2])]),
    ]
  end
  let(:params) do
    {
      id: product.unique_permalink,
      name: product.name,
      description: "A description",
      price_currency_type: "usd",
      price_cents: product.price_cents,
      customizable_price: false,
      covers: [],
      files: files.each_with_index.map { |f, i| { external_id: f.external_id, url: f.url, display_name: f.display_name, description: "", position: i } },
      has_same_rich_content_for_all_variants: true,
      rich_content: pages.map { |p| { id: p.external_id, title: p.title, description: { type: "doc", content: p.description } } },
      variants: [],
      confirmed_removed_variant_ids: [],
      confirmed_removed_rich_content_ids: [],
      preserved_rich_content_ids: pages.map(&:external_id),
      rich_content_provenance_version: 2,
    }
  end

  it "builds no folder archive and enqueues no build when the content is saved" do
    post :update, params: params, as: :json

    expect(response).to be_successful
    expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)
    expect(product.reload.product_files_archives.folder_archives.alive.count).to eq(0)
  end

  it "keeps a ready archive whose folder the save left unchanged" do
    folder_id = pages.first.description.first["attrs"]["uid"]
    archive = product.product_files_archives.create!(folder_id:, product_files: files[0, 2])
    archive.mark_in_progress!
    archive.mark_ready!

    post :update, params: params, as: :json

    expect(response).to be_successful
    expect(archive.reload).to be_alive
  end
end
