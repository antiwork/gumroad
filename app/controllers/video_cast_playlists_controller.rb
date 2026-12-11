# frozen_string_literal: true

# The HLS playlist of one purchased video, for a cast device (Chromecast, AirPlay). The device fetches
# it itself, with none of the buyer's cookies and from its own origin, so the token in the path is the
# only credential: UrlRedirectsController#cast_source hands it out behind the same checks as the
# page, it names one url_redirect and it expires (UrlRedirect::CAST_TOKEN_VALID_FOR). Every fetch
# checks again that access has not ended since. The segment URLs inside are signed, as on the page.
class VideoCastPlaylistsController < ApplicationController
  before_action :fetch_url_redirect
  before_action :fetch_product_file

  def show
    playlist = @product_file.hls_playlist
    return e404 if playlist.blank?

    # The page records the watch event when the cast starts (the remote player reports play), so this
    # only starts a rental's clock, which it does once.
    @url_redirect.mark_rental_as_viewed!

    # A Chromecast receiver reads the playlist with a cross-origin request.
    response.set_header("Access-Control-Allow-Origin", "*")
    response.set_header("Cache-Control", "no-store")
    response.set_header("X-Robots-Tag", "noindex, nofollow")
    render plain: playlist, content_type: "application/x-mpegurl"
  end

  private
    def fetch_url_redirect
      @url_redirect = UrlRedirect.find_by_cast_token(params[:token])
      return e404 if @url_redirect.nil?
      return e404 unless @url_redirect.video_casting_enabled?
      return e404 if @url_redirect.access_ended?

      installment = @url_redirect.installment
      e404 if installment.present? && (installment.deleted? || installment.seller&.suspended?)
    end

    def fetch_product_file
      @product_file = @url_redirect.product_file(params[:product_file_id])
      e404 unless @product_file&.streamable?
    end
end
