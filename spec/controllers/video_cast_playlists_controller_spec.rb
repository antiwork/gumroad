# frozen_string_literal: true

require "spec_helper"

describe VideoCastPlaylistsController do
  let(:seller) { create(:named_seller) }
  let(:product) { create(:product, user: seller) }
  let!(:video) { create(:streamable_video, link: product, is_transcoded_for_hls: true) }
  let(:purchase) { create(:purchase, link: product) }
  let(:url_redirect) { create(:url_redirect, link: product, purchase:) }
  let(:playlist) { "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1191000\nhttps://hls.example.com/hls_480p_.m3u8\n" }

  before do
    Feature.activate_user(:video_casting, seller)
    allow_any_instance_of(ProductFile).to receive(:hls_playlist).and_return(playlist)
  end

  def get_playlist(token: url_redirect.cast_token, product_file_id: video.external_id)
    get :show, params: { token:, product_file_id: }
  end

  it "answers the playlist to a request with no session, readable from any origin" do
    get_playlist

    expect(response).to be_successful
    expect(response.media_type).to eq("application/x-mpegurl")
    expect(response.body).to eq(playlist)
    expect(response.headers["Access-Control-Allow-Origin"]).to eq("*")
    expect(response.headers["Cache-Control"]).to include("no-store")
  end

  it "starts the clock of a rental" do
    url_redirect.update!(is_rental: true)

    expect { get_playlist }.to change { url_redirect.reload.rental_first_viewed_at }.from(nil)
  end

  it "answers 404 when the flag is off for the seller" do
    Feature.deactivate_user(:video_casting, seller)

    expect { get_playlist }.to raise_error(ActionController::RoutingError)
  end

  it "answers 404 for a token that has expired" do
    token = url_redirect.cast_token

    travel_to(UrlRedirect::CAST_TOKEN_VALID_FOR.from_now + 1.minute) do
      expect { get_playlist(token:) }.to raise_error(ActionController::RoutingError)
    end
  end

  it "answers 404 for a token that is not one" do
    expect { get_playlist(token: "garbage") }.to raise_error(ActionController::RoutingError)
    expect { get_playlist(token: url_redirect.token) }.to raise_error(ActionController::RoutingError)
  end

  it "answers 404 for a token made for another purpose" do
    token = url_redirect.secure_external_id(scope: "something_else", expires_at: 1.hour.from_now)

    expect { get_playlist(token:) }.to raise_error(ActionController::RoutingError)
  end

  it "answers 404 for a file that is not in this purchase" do
    other_video = create(:streamable_video, is_transcoded_for_hls: true)

    expect { get_playlist(product_file_id: other_video.external_id) }.to raise_error(ActionController::RoutingError)
  end

  it "answers 404 for a file that cannot be streamed" do
    pdf = create(:product_file, link: product)

    expect { get_playlist(product_file_id: pdf.external_id) }.to raise_error(ActionController::RoutingError)
  end

  context "when access ended after the token was handed out" do
    let!(:token) { url_redirect.cast_token }

    it "answers 404 after a refund" do
      purchase.update!(stripe_refunded: true)

      expect { get_playlist(token:) }.to raise_error(ActionController::RoutingError)
    end

    it "answers 404 after access was revoked" do
      purchase.update!(is_access_revoked: true)

      expect { get_playlist(token:) }.to raise_error(ActionController::RoutingError)
    end

    it "answers 404 after an open chargeback" do
      purchase.update!(chargeback_date: Time.current)

      expect { get_playlist(token:) }.to raise_error(ActionController::RoutingError)
    end

    it "answers 404 after a rental expired" do
      purchase.update!(is_rental: true)
      purchase.update!(rental_expired: true)

      expect { get_playlist(token:) }.to raise_error(ActionController::RoutingError)
    end
  end
end
