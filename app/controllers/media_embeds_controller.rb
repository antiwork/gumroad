# frozen_string_literal: true

# The frame for an embed saved while Iframely served it, now that only Gumroad can: the provider's
# player when one plays the page, else a card that links to it.
class MediaEmbedsController < ApplicationController
  CACHE_EXPIRY = 1.day

  # The frame sits on a seller's page and is the same for every visitor: it sets no cookie, so a
  # shared cache can keep it. Not even the profiler's, which carries its tokens to team members.
  prepend_before_action { request.session_options[:skip] = true }
  skip_before_action :set_gumroad_guid
  skip_before_action :authorize_rack_mini_profiler

  def frame
    @page = MediaEmbeds::LegacyEmbeds.page_uri(params[:url])
    return head :not_found unless @page

    expires_in CACHE_EXPIRY, public: true
    # The page is not fetched: anyone can ask this frame for any URL.
    embed = MediaEmbeds::Providers.for_page(@page)
    return redirect_to(embed.src, allow_other_host: true) if embed

    @path = path_after_host
    render layout: false
  end

  private
    # The card shows the host on a line of its own, so the line under it carries only the rest.
    def path_after_host
      path = [@page.request_uri, @page.fragment].compact_blank.join("#")
      path unless path == "/"
    end

    # Forgery protection would write an XSRF-TOKEN cookie, and the frame has no form to protect.
    def protect_against_forgery?
      false
    end
end
