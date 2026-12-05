# frozen_string_literal: true

# A seller pastes a Lemon Squeezy API key, and their products come over as drafts. The catalog becomes a
# PartnerMigration, so the seller confirms it and follows it on the pages of PartnerMigrationsController.
class LemonSqueezyImportsController < ApplicationController
  before_action :hide_layouts
  before_action :hide_from_search_results
  before_action :authenticate_user!
  before_action { e404 unless Feature.active?(:lemon_squeezy_import, current_user) }

  def new
  end

  def create
    _migration, code = LemonSqueezy::Import.start!(api_key: params[:lemon_squeezy_api_key])
    # The same session key as an onboarding link, so the code never appears in a URL.
    session[PartnerMigrationsController::SESSION_KEY] = code
    redirect_to partner_migration_path, status: :see_other
  rescue LemonSqueezy::Import::Error, LemonSqueezy::Api::Error => e
    @error_message = e.message
    render :new, status: :unprocessable_entity
  rescue LemonSqueezy::Api::TemporaryError, PartnerMigration::PartError, *INTERNET_EXCEPTIONS => e
    Rails.logger.info("Lemon Squeezy import not started (#{e.class})")
    @error_message = "We could not read your Lemon Squeezy account. Try again in a few minutes."
    render :new, status: :unprocessable_entity
  end

  private
    def hide_layouts
      @hide_layouts = true
    end

    def hide_from_search_results
      headers["X-Robots-Tag"] = "noindex"
    end
end
