# frozen_string_literal: true

require "spec_helper"

describe WithCdnUrl do
  let(:product) { create(:product, description: "<p>Read <img src='https://s3.example.com/cover.png'></p>") }

  before do
    stub_const("CDN_URL_MAP", { "https://s3.example.com" => "https://cdn.example.com" })
  end

  it "rewrites the requested attribute's URLs without materializing unrelated serialized attributes" do
    legacy_json = JSON.pretty_generate("sections" => [], "main_section_index" => 0)
    Link.where(id: product.id).update_all("json_data = #{Link.connection.quote(legacy_json)}")
    product.reload
    expect(product).not_to be_changed

    expect(product.description).to eq("<p>Read <img src='https://cdn.example.com/cover.png'></p>")
    expect(product).not_to be_changed
    expect { product.with_lock { } }.not_to raise_error
    expect(product.read_attribute_before_type_cast(:json_data)).to eq(legacy_json)
  end

  it "preserves nil descriptions" do
    product.description = nil
    expect(product.description).to be_nil
  end

  it "reads unsaved description edits without persisting them" do
    product.description = "https://s3.example.com/new.png"
    expect(product.description).to eq("https://cdn.example.com/new.png")
    expect(product.reload.description).to include("cover.png")
  end
end
