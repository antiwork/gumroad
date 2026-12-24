# frozen_string_literal: true

require "spec_helper"

describe JsonData do
  # This can be any model, but I'm using the Purchase model for the tests. I could not
  # find a way to create a mock model which included JsonData.
  let(:model) do
    create(:purchase)
  end

  describe "attr_json_data_accessor" do
    describe "attr_json_data_reader" do
      it "returns the value of the attribute" do
        model.json_data = { "locale" => :en }
        expect(model.locale.to_sym).to eq(:en)
      end

      it "returns the default value when attribute not set or blank" do
        model.json_data = { "locale" => nil }
        expect(model.locale.to_sym).to eq(:en)
      end
    end

    describe "attr_json_data_writer" do
      it "sets the attribute in json_data" do
        model.locale = :ja
        expect(model.json_data["locale"].to_sym).to eq(:ja)
      end
    end
  end

  describe "json_data" do
    before do
      model.json_data = nil
    end

    it "returns an empty hash if not initialized" do
      expect(model.json_data).to eq({})
    end

    context "when the stored column is NULL" do
      let(:user) { create(:user) }
      let(:stale) do
        User.find(user.id).tap { |record| record.update_column(:json_data, nil) }
      end

      before { stale.reload }

      it "does not leave the record dirty just because an accessor was read" do
        stale.payout_threshold_cents

        expect(stale.changed?).to be(false)
      end

      it "can still be locked after an accessor was read" do
        stale.payout_threshold_cents

        expect { stale.with_lock { stale.id } }.not_to raise_error
      end

      it "starts tracking the attribute again once a caller writes into it" do
        stale.payout_threshold_cents = 7777

        expect(stale.json_data_changed?).to be(true)
        stale.save!
        expect(User.find(user.id).payout_threshold_cents).to eq(7777)
      end
    end
  end

  describe "assigning nil on a saved row" do
    let(:user) { create(:user) }
    let(:record) { User.find(user.id) }

    before { user.update!(payout_threshold_cents: 7777) }

    it "clears the stored data when nil is assigned and the record saved" do
      record.json_data = nil
      record.save!

      expect(User.find(user.id).json_data).to eq({})
    end

    it "clears the stored data on update!(json_data: nil)" do
      record.update!(json_data: nil)

      expect(User.find(user.id).json_data).to eq({})
    end

    it "does not dirty the record on a plain read" do
      record.json_data
      record.payout_threshold_cents

      expect(record.changed?).to be(false)
    end

    it "does not dirty the record when nil is assigned over a NULL column and then read" do
      record.update_column(:json_data, nil)
      record.reload
      record.json_data = nil
      record.json_data

      expect(record.changed?).to be(false)
    end

    it "persists a write made into the returned hash" do
      record.json_data["au_backtax_sales_cents"] = 4321
      record.save!

      expect(User.find(user.id).json_data).to include("au_backtax_sales_cents" => 4321, "payout_threshold_cents" => 7777)
    end

    it "persists a write made into the hash returned for a NULL column" do
      record.update_column(:json_data, nil)
      record.reload
      record.json_data["au_backtax_sales_cents"] = 4321
      record.save!

      expect(User.find(user.id).json_data).to eq("au_backtax_sales_cents" => 4321)
    end
  end

  describe "stored json_data with legacy escape sequences" do
    let(:user) { create(:named_seller) }
    let(:raw) { '{"gumroad_day_timezone":"Pacific Time (US \\u0026 Canada)","payout_frequency":"weekly"}' }

    before do
      User.where(id: user.id).update_all(["json_data = ?", raw])
    end

    it "does not leave the record dirty when a reader decodes the stored text" do
      record = User.find(user.id)
      record.payout_frequency

      expect(record.changed?).to be(false)
    end

    it "can still be locked after an accessor was read" do
      record = User.find(user.id)
      record.payout_frequency

      expect { record.with_lock { record.id } }.not_to raise_error
    end

    it "still tracks and persists a write made after the read" do
      record = User.find(user.id)
      record.payout_frequency
      record.payout_threshold_cents = 7777

      expect(record.json_data_changed?).to be(true)
      record.save!
      expect(User.find(user.id).payout_threshold_cents).to eq(7777)
    end
  end

  describe "json_data_for_attr" do
    it "gets the attribute in json_data" do
      model.json_data = { "attribute" => "hi" }
      expect(model.json_data_for_attr("attribute", default: "default")).to eq("hi")
    end

    it "returns the default if json_data is nil" do
      model.json_data = nil
      expect(model.json_data_for_attr("attribute", default: "default")).to eq("default")
    end

    it "returns the default if the attribute does not exist in json_data" do
      model.json_data = {}
      expect(model.json_data_for_attr("attribute", default: "default")).to eq("default")
    end

    it "returns the default if the attribute does exist but is not present" do
      model.json_data = { "attribute" => "" }
      expect(model.json_data_for_attr("attribute", default: "default")).to eq("default")
    end

    it "returns the default if the attribute does exist but is nil" do
      model.json_data = { "attribute" => nil }
      expect(model.json_data_for_attr("attribute", default: "default")).to eq("default")
    end

    it "returns nil if the attribute does not exist in json_data and no default" do
      model.json_data = {}
      expect(model.json_data_for_attr("attribute")).to be_nil
    end
  end

  describe "set_json_data_for_attr" do
    it "sets the attribute in json_data" do
      model.set_json_data_for_attr("attribute", "hi")
      expect(model.json_data["attribute"]).to eq("hi")
    end
  end

  describe "concurrent writers" do
    let!(:user) { create(:user) }

    it "keeps an attribute another writer set after this instance loaded json_data" do
      stale = User.find(user.id)
      stale.payout_threshold_cents

      fresh = User.find(user.id)
      fresh.au_backtax_sales_cents = 4321
      fresh.save!

      stale.payout_threshold_cents = 9999
      stale.save!

      expect(user.reload.au_backtax_sales_cents).to eq(4321)
      expect(user.payout_threshold_cents).to eq(9999)
    end

    it "still deletes a key this instance removed" do
      user.update!(gumroad_day_timezone: "UTC")

      stale = User.find(user.id)
      stale.json_data

      User.find(user.id).update!(au_backtax_sales_cents: 4321)

      stale.json_data.delete("gumroad_day_timezone")
      stale.save!

      expect(user.reload.json_data).not_to have_key("gumroad_day_timezone")
      expect(user.au_backtax_sales_cents).to eq(4321)
    end

    it "lets this instance overwrite a key the other writer also set" do
      stale = User.find(user.id)
      stale.json_data

      User.find(user.id).update!(au_backtax_sales_cents: 4321)

      stale.au_backtax_sales_cents = 1111
      stale.save!

      expect(user.reload.au_backtax_sales_cents).to eq(1111)
    end

    it "does not read the row back when json_data is untouched" do
      expect(User).not_to receive(:unscoped)

      user.update!(name: "Fresh name")
    end
  end

  describe "corrupt non-Hash json_data" do
    let!(:user) { create(:user) }

    it "allows a rewrite save when the stored value is a JSON string scalar" do
      user.update_column(:json_data, '"not a hash"')
      user.reload
      user[:json_data] = {}
      user.payout_threshold_cents = 1234

      expect { user.save! }.not_to raise_error
      expect(user.reload.payout_threshold_cents).to eq(1234)
    end
  end

  describe "varchar column limit" do
    let(:limit) { Purchase.columns_hash["json_data"].limit }

    it "saves json_data that fills the column exactly" do
      model.json_data = { "k" => "" }
      model.json_data = { "k" => "x" * (limit - model.json_data.to_json.length) }

      expect { model.save! }.not_to raise_error
      expect(model.reload.read_attribute_before_type_cast(:json_data).length).to eq(limit)
    end

    it "raises on an update that outgrows the column and keeps the stored value" do
      model.update!(locale: "pt-BR")
      stored_json_data = model.reload.read_attribute_before_type_cast(:json_data)

      expect { model.update!(last_content_page_id: "p" * limit) }.to raise_error(ActiveRecord::ValueTooLong, /over the #{limit}-character column/)
      expect(model.reload.read_attribute_before_type_cast(:json_data)).to eq(stored_json_data)
    end

    it "raises on a create that outgrows the column and stores nothing" do
      product = create(:product)

      expect { create(:purchase, link: product, last_content_page_id: "p" * limit) }.to raise_error(ActiveRecord::ValueTooLong, /over the #{limit}-character column/)
      expect(Purchase.where(link: product).count).to eq(0)
    end

    it "raises when a before_create callback pushes json_data past the column" do
      product = create(:product)
      allow_any_instance_of(Purchase).to receive(:assign_is_multiseat_license).and_wrap_original do |original|
        original.receiver.last_content_page_id = "p" * limit
        original.call
      end

      expect { create(:purchase, link: product) }.to raise_error(ActiveRecord::ValueTooLong, /over the #{limit}-character column/)
      expect(Purchase.where(link: product).count).to eq(0)
    end
  end
end
