# frozen_string_literal: true

# The first page of a buyer who made an account from a receipt and just confirmed it. It plays while
# their guest purchases join the account, then opens the library.
class Library::WelcomesController < Sellers::BaseController
  layout "inertia"

  # As in LibraryController: a suspended account keeps the products it bought.
  skip_before_action :check_suspended

  def show
    authorize Purchase, :index?

    # The library has its own answer to an unconfirmed account and to one without purchases.
    unless logged_in_user.confirmed? && logged_in_user.purchases.visible_in_library.exists?
      return redirect_to library_path
    end

    set_meta_tag(title: "Building your library")
    presenter = LibraryWelcomePresenter.new(logged_in_user)
    render inertia: "Library/Welcome", props: {
      products: -> { presenter.products },
      ready: -> { presenter.ready? },
    }
  end
end
