# frozen_string_literal: true

class ProductFilesUtilityController < ApplicationController
  include SignedUrlHelper

  # The fetch runs on the request thread, so it has to fail well inside the 120s Rack::Timeout. Net::HTTP
  # defaults to 60s connect plus 60s read, and the gem follows up to 10 redirects, each with that budget.
  EXTERNAL_LINK_OPEN_TIMEOUT_SECONDS = 5
  EXTERNAL_LINK_READ_TIMEOUT_SECONDS = 10
  EXTERNAL_LINK_MAX_REDIRECTS = 3

  layout "inertia", only: :read_product_file

  before_action :authenticate_user!

  before_action :set_product, only: %i[download_product_files read_product_file download_folder_archive]

  def external_link_title
    response = SsrfFilter.get(
      params.require(:url),
      max_redirects: EXTERNAL_LINK_MAX_REDIRECTS,
      http_options: {
        open_timeout: EXTERNAL_LINK_OPEN_TIMEOUT_SECONDS,
        read_timeout: EXTERNAL_LINK_READ_TIMEOUT_SECONDS,
      }
    )
    title = Nokogiri::HTML(response.body).title
    title = "Untitled" if title.blank?

    render json: {
      success: true,
      title:
    }
  rescue
    render json: { success: false }
  end

  def download_product_files
    product_files = downloadable_product_files.by_external_ids(params[:product_file_ids])
    e404 if product_files.blank?

    url_redirect = @product.url_redirects.build
    if request.format.json?
      render(json: { files: product_files.map { { url: url_redirect.signed_location_for_file(_1, allow_unstamped: true), filename: _1.filename_with_extension } } })
    else
      # Non-JSON requests to this controller route pass an array with a single product file ID for `product_file_ids`
      redirect_to(url_redirect.signed_location_for_file(product_files.first, allow_unstamped: true), allow_other_host: true)
    end
  rescue Aws::S3::Errors::NotFound => e
    ErrorNotifier.notify(e, context: { product_id: @product.id, product_file_ids: params[:product_file_ids] })
    message = "This file is no longer available. Please re-upload it."
    if request.format.json?
      render(json: { error: message }, status: :not_found)
    else
      flash[:warning] = message
      redirect_to(edit_link_url(@product.unique_permalink))
    end
  end

  # The seller's own look inside a saved PDF, from its row in the editor: the reader a buyer gets, with no
  # purchase behind it, so it keeps no reading position on the server. It reads the file as uploaded, since
  # a stamp is made per purchase.
  def read_product_file
    product_file = downloadable_product_files.by_external_ids([params[:product_file_id]]).first
    e404 unless product_file&.pdf?

    title = product_file.name_displayable
    set_meta_tag(title:)
    render inertia: "UrlRedirects/Read", props: {
      read_id: product_file.external_id,
      url: signed_download_url_for_s3_key_and_filename(product_file.s3_key, product_file.s3_filename, cache_group: "read"),
      url_redirect_id: "",
      purchase_id: nil,
      product_file_id: product_file.external_id,
      latest_media_location: nil,
      title:,
      file_type: "pdf",
    }
  rescue Aws::S3::Errors::NotFound => e
    ErrorNotifier.notify(e, context: { product_id: @product.id, product_file_id: params[:product_file_id] })
    flash[:warning] = "This file is no longer available. Please re-upload it."
    redirect_to(edit_link_url(@product.unique_permalink))
  end

  def download_folder_archive
    variant = @product.alive_variants.find_by_external_id(params[:variant_id]) if params[:variant_id].present?
    owner = variant || @product
    folder_id = params[:folder_id]
    archive = owner.product_files_archives.latest_ready_folder_archive(folder_id)
    GenerateProductFilesArchivesJob.enqueue_for(owner, folder_id) if archive.nil?

    if request.format.json?
      # The frontend appends Google Analytics query parameters to the signed S3 URL
      # in staging and production (which breaks the URL), so we instead return the
      # controller route that can be used to be redirected to the signed URL
      url = download_folder_archive_url(folder_id, { variant_id: params[:variant_id], product_id: params[:product_id] }) if archive.present?
      render json: { url:, **ProductFilesArchive.folder_poll_status(owner, folder_id, ready: archive.present?) }
    else
      if archive.nil?
        e404 unless ProductFilesArchive.folder_poll_status(owner, folder_id, ready: false)[:status] == "preparing"

        flash[:warning] = ProductFilesArchive::PREPARING_DOWNLOAD_MESSAGE
        return redirect_to("#{edit_link_url(@product.unique_permalink)}/content")
      end

      redirect_to(signed_download_url_for_s3_key_and_filename(archive.s3_key, archive.s3_filename), allow_other_host: true)
      archive.record_download!
    end
  end

  private
    # The editor's file list is the seller's whole library, so a requested id can name a row attached to
    # another of their products. A collaborator reaches only this product's rows; the seller keeps the
    # whole library.
    def downloadable_product_files
      scope = @product.user.alive_product_files_preferred_for_product(@product)
      @product.user == current_seller ? scope : scope.where(link: @product)
    end

    def set_product
      @product = Link.find_by_external_id(params[:product_id])
      e404 unless product_accessible_by_current_user?(@product)

      authorize @product, :edit?
    end
end
