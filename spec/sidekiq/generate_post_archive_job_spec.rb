# frozen_string_literal: true

require "spec_helper"

describe GeneratePostArchiveJob do
  let(:post) { create(:installment) }

  before { create(:product_file, link: nil, installment: post) }

  it "creates one ZIP row of the post's files" do
    2.times { described_class.new.perform(post.id) }

    archive = post.product_files_archives.alive.sole
    expect(archive.folder_id).to be_nil
    expect(archive.product_files).to eq(post.product_files.alive.to_a)
  end

  it "skips deleted and missing posts" do
    post.mark_deleted!

    described_class.new.perform(post.id)
    described_class.new.perform(-1)

    expect(ProductFilesArchive.count).to eq(0)
  end
end
