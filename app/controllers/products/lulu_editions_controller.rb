# frozen_string_literal: true

# How Lulu prints one version of a product. The editor saves this at once, apart from the product.
class Products::LuluEditionsController < Sellers::BaseController
  before_action :fetch_version

  def show
    render_edition(@version.lulu_edition)
  end

  def update
    return render_error("Save the product as a printed edition before setting up Lulu.") unless @version.is_printed_edition?
    # Lulu charges us, so the buyer has to pay us and not the seller.
    return render_error("Lulu can't print this version, because its payments go straight to a connected Stripe account. Reload this page to see what to do.") if stripe_account_connected?
    # By turning Lulu on, the seller agrees that it gets each buyer's name and address. A collaborator can't agree for them.
    return render_error("Only the seller can turn on printing with Lulu.") unless @version.lulu_edition || current_seller == @product.user

    book_format = Lulu::BookFormat.new(size: params[:size], ink: params[:ink], binding: params[:binding])
    return render_error("Lulu can't print these choices. Choose another binding, ink or page size.") unless book_format.valid?

    files = params.permit(:interior_url, :cover_url).to_h.symbolize_keys
    return render_error("Upload a PDF.") unless files.values.all? { uploaded_pdf?(_1.to_s) }

    edition = LuluEdition.create_with(pod_package_id: book_format.pod_package_id, revision: SecureRandom.uuid).create_or_find_by!(base_variant: @version)
    edition.change!(book_format:, **files)
    render_edition(edition)
  end

  def destroy
    @version.lulu_edition&.destroy!
    render_edition(nil)
  end

  private
    def fetch_version
      fetch_product_and_enforce_access
      authorize @product, :update?
      e404 unless Lulu.enabled_for?(@product)
      @version = @product.alive_variants.find_by_external_id(params[:variant_id]) || e404
    end

    def uploaded_pdf?(url)
      url.start_with?("#{S3_BASE_URL}attachments/#{current_seller.external_id}/") && url.exclude?("..") && !url.match?(/%2f/i) && url.downcase.end_with?(".pdf")
    end

    def render_edition(edition)
      render json: {
        is_printed_edition: @version.is_printed_edition?,
        edition: edition && LuluEditionPresenter.new(edition).props,
        options: LuluEditionPresenter.options,
        stripe_account_connected: stripe_account_connected?,
      }
    end

    # The seller's, also when a collaborator edits the product.
    def stripe_account_connected? = @product.user.has_stripe_account_connected?

    def render_error(error)
      render json: { error: }, status: :unprocessable_entity
    end
end
