# frozen_string_literal: true

require "spec_helper"

describe SearchMigration::Indices do
  include_context "with two search clusters"

  def definition(cluster, index)
    cluster.indices.get(index:).values.first
  end

  describe ".sync" do
    it "gives the target the indices of the source and returns the uuids of both" do
      uuids = described_class.sync("elasticsearch")

      expect(uuids.keys).to match_array(SearchMigration.index_names)
      SearchMigration.index_names.each do |index|
        original, copy = [source, target].map { definition(_1, index) }
        expect(copy["mappings"]).to eq(original["mappings"])
        expect(copy["settings"]["index"].slice("analysis", "sort", "mapping")).to eq(original["settings"]["index"].slice("analysis", "sort", "mapping"))
        expect(uuids[index]).to eq([original, copy].map { _1["settings"]["index"]["uuid"] })
      end
    end

    it "adds the fields the source got since" do
      described_class.sync("elasticsearch")
      source.indices.put_mapping(index: AudienceMember.index_name, body: { properties: { new_field: { type: "keyword" } } })

      expect { described_class.sync("elasticsearch") }.not_to change { definition(target, AudienceMember.index_name)["settings"] }
      expect(definition(target, AudienceMember.index_name)["mappings"]["properties"]["new_field"]).to eq("type" => "keyword")
    end

    context "in production" do
      let(:indices) { ["audience_members_v1-test", "product_page_views-2026-12-test"] }

      before do
        allow(Rails.env).to receive(:production?).and_return(true)
        allow(SearchMigration).to receive(:index_names).and_return(["audience_members", "product_page_views"])
        source.indices.delete(index: indices, ignore_unavailable: true)
        source.indices.create(index: indices.first, body: { aliases: { audience_members: {} } })
        source.indices.create(index: indices.last, body: { aliases: { product_page_views: {} }, settings: { number_of_shards: 6 } })
        source.indices.put_index_template(
          name: described_class::TEMPLATE,
          body: { index_patterns: ["product_page_views-*"], template: { aliases: { product_page_views: {} }, settings: { number_of_shards: 6, number_of_replicas: 1 } } }
        )
      end

      after do
        source.indices.delete(index: indices, ignore_unavailable: true)
        [source, target].each { _1.indices.delete_index_template(name: described_class::TEMPLATE, ignore: 404) }
      end

      it "keeps the aliases and sets the shards for the new cluster, also for the page views of coming months" do
        described_class.sync("elasticsearch")
        target.indices.create(index: "product_page_views-2027-01-test")

        indices_on_target = target.indices.get(index: ["audience_members", "product_page_views"])
        expect(indices_on_target.transform_values { _1["settings"]["index"].values_at("number_of_shards", "number_of_replicas") }).to eq(
          "audience_members_v1-test" => ["3", "1"],
          "product_page_views-2026-12-test" => ["1", "1"],
          "product_page_views-2027-01-test" => ["1", "1"],
        )
      end
    end
  end
end
