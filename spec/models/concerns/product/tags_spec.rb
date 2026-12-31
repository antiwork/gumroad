# frozen_string_literal: true

require "spec_helper"

describe Product::Tags do
  before do
    @product = create(:product)
    @alpha = create(:tag, name: "alpha")
    @beta = create(:tag, name: "beta")
    @gamma = create(:tag, name: "gamma")
  end

  describe "#save_tags!" do
    it "raises when the tag list is not an array" do
      expect { @product.save_tags!({ "0" => "alpha" }) }.to raise_error(ArgumentError)
    end

    it "saves the given tag list" do
      @product.save_tags!(["gamma", "beta"])

      expect(@product.reload.tags.pluck(:name)).to contain_exactly("beta", "gamma")
    end

    it "removes tags that are no longer in the list" do
      @product.save_tags!(["alpha", "beta"])
      @product.save_tags!(["beta"])

      expect(@product.reload.tags.pluck(:name)).to contain_exactly("beta")
    end

    it "takes the tags rows in tag-id order, not the caller's order" do
      expect(@product).to receive(:tag!).with("alpha").ordered
      expect(@product).to receive(:tag!).with("gamma").ordered

      @product.save_tags!(["gamma", "alpha"])
    end

    it "interleaves removals and additions, so swapping two tags cannot invert the lock order" do
      @product.save_tags!(["beta"])

      expect(@product).to receive(:tag!).with("alpha").ordered
      expect(@product).to receive(:untag!).with("beta").ordered

      @product.save_tags!(["alpha"])
    end

    it "removes before it adds when both spellings resolve to the same tag row" do
      @product.save_tags!(["alpha"])

      expect(@product).to receive(:untag!).with("alpha").ordered
      expect(@product).to receive(:tag!).with("ALPHA").ordered

      @product.save_tags!(["ALPHA"])
    end

    it "accepts an existing tag re-spelled in a different case" do
      @product.save_tags!(["alpha"])

      expect { @product.save_tags!(["ALPHA"]) }.not_to raise_error
      expect(@product.reload.tags.pluck(:name)).to eq(["alpha"])
    end

    it "reuses an existing tag when the submitted spelling differs only in whitespace" do
      existing = create(:tag, name: "greeting cards")

      expect { @product.save_tags!(["greeting  cards"]) }.not_to change { Tag.count }
      expect(@product.reload.tags).to eq([existing])
    end

    it "keeps an existing tag when the product that already has it is saved with a whitespace variant" do
      @product.save_tags!(["greeting cards"])

      expect { @product.save_tags!([" greeting  cards "]) }.not_to change { Tag.count }
      expect(@product.reload.tags.pluck(:name)).to eq(["greeting cards"])
    end

    it "orders by the tag row a name resolves to, not the spelling" do
      accented = create(:tag, name: "café")
      plain = create(:tag, name: "zeta")
      @product.save_tags!([plain.name])

      expect(Tag.find_by(name: "cafe")).to eq(accented)
      expect(@product).to receive(:tag!).with("cafe").ordered
      expect(@product).to receive(:untag!).with("zeta").ordered

      @product.save_tags!(["cafe"])
    end

    it "orders a mixed-case addition by the row it resolves to" do
      @product.save_tags!(["gamma"])

      expect(@product).to receive(:tag!).with("ALPHA").ordered
      expect(@product).to receive(:untag!).with("gamma").ordered

      @product.save_tags!(["ALPHA"])
    end
  end

  describe "#product_taggings" do
    it "traverses the taggings in tag-id order, so every writer locks the same rows in the same order" do
      create(:product_tagging, product: @product, tag: @gamma)
      create(:product_tagging, product: @product, tag: @alpha)
      create(:product_tagging, product: @product, tag: @beta)

      expect(@product.product_taggings.map(&:tag_id)).to eq([@alpha.id, @beta.id, @gamma.id])
    end
  end
end
