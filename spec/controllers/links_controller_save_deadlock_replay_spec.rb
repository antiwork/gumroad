# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller, name: "Old name") }
  let(:paragraph) { [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Files" }] }] }
  let!(:page) { create(:rich_content, entity: product, title: "Files", description: paragraph) }

  before { sign_in seller }

  def editor_save_params
    {
      id: product.unique_permalink,
      name: "New name",
      description: "A description",
      price_currency_type: "usd",
      price_cents: product.price_cents,
      customizable_price: false,
      covers: [],
      files: [],
      has_same_rich_content_for_all_variants: true,
      rich_content: [
        { id: page.external_id, title: "Renamed files", description: { type: "doc", content: paragraph } },
        { id: "client-page", title: "More files", description: { type: "doc", content: paragraph } },
      ],
      variants: [],
      confirmed_removed_variant_ids: [],
      confirmed_removed_rich_content_ids: [],
      preserved_rich_content_ids: [],
      rich_content_provenance_version: 2,
    }
  end

  # Raises late in the save, after the rich content pages were written and the
  # permitted params were edited in place, so the replay must start clean.
  def deadlock_late_in_save(times:)
    attempts = 0
    allow_any_instance_of(Link).to receive(:recompute_is_licensed!).and_wrap_original do |original, *args|
      attempts += 1
      raise ActiveRecord::Deadlocked, "Deadlock found when trying to get lock" if attempts <= times
      original.call(*args)
    end
    -> { attempts }
  end

  it "replays the save once when MySQL picks it as a deadlock victim" do
    attempts = deadlock_late_in_save(times: 1)
    allow(ErrorNotifier).to receive(:notify)

    post :update, params: editor_save_params, as: :json

    expect(response).to be_successful
    expect(attempts.call).to eq(2)
    expect(product.reload.name).to eq("New name")
    expect(product.alive_rich_contents.order(:position).map { [_1.title, _1.description] }).to eq(
      [["Renamed files", paragraph], ["More files", paragraph]]
    )
    expect(product.rich_contents.where(title: "More files").count).to eq(1)
    expect(response.parsed_body.dig("rich_content_id_mappings", "client-page")).to eq(
      product.alive_rich_contents.find_by(title: "More files").external_id
    )
    expect(ErrorNotifier).not_to have_received(:notify)
  end

  it "answers the retryable busy 409 when the replay deadlocks too, with nothing written" do
    attempts = deadlock_late_in_save(times: 2)
    allow(ErrorNotifier).to receive(:notify)

    post :update, params: editor_save_params, as: :json

    expect(attempts.call).to eq(2)
    expect(response).to have_http_status(:conflict)
    expect(response.parsed_body["error_code"]).to eq("product_save_busy")
    expect(response.headers["Retry-After"]).to be_present
    expect(product.reload.name).to eq("Old name")
    expect(product.alive_rich_contents.map(&:title)).to eq(["Files"])
    expect(ErrorNotifier).to have_received(:notify).with(
      an_instance_of(ActiveRecord::Deadlocked), hash_including(product_id: product.id, deadlock_replayed: true)
    )
  end
end
