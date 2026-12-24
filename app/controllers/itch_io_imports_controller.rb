# frozen_string_literal: true

# A seller pastes an itch.io API key and picks projects, and those come over as drafts. The picked projects
# are a PartnerMigration, so the seller confirms them and follows them on the pages of
# PartnerMigrationsController. No page or URL carries the key back: it stays encrypted on the migration.
class ItchIoImportsController < ApplicationController
  UNREACHABLE_MESSAGE = "We could not reach itch.io. Try again in a few minutes."
  EXPIRED_MESSAGE = "This import expired and we erased your API key. Enter the key again to start over."
  TEMPORARY_ERRORS = [ItchIo::Api::TemporaryError, PartnerMigration::PartError, *INTERNET_EXCEPTIONS].freeze

  before_action :hide_layouts
  before_action :hide_from_search_results
  before_action :authenticate_user!
  before_action { e404 unless Feature.active?(:itch_io_import, current_user) }
  before_action :load_import, only: [:projects, :update_projects]

  def new
  end

  # Stores every project that can come over, so the key has a place to stay while the seller picks.
  def create
    store(ItchIo::Import.new(params[:itch_io_api_key]))
    redirect_to itch_io_import_projects_path, status: :see_other
  rescue ItchIo::Import::Error, ItchIo::Api::Error => e
    render_key_form(e.message)
  rescue *TEMPORARY_ERRORS => e
    render_key_form(unreachable(e))
  end

  def projects
    list_projects
  rescue ItchIo::Api::Error => e
    render_key_form(e.message)
  rescue *TEMPORARY_ERRORS => e
    render_key_form(unreachable(e))
  end

  def update_projects
    project_ids = Array(params[:project_ids]).grep(String)
    store(@import, project_ids:)
    redirect_to partner_migration_path, status: :see_other
  rescue ItchIo::Import::Error => e
    @error_message = e.message
    list_projects(selected_ids: project_ids.to_set)
    render :projects, status: :unprocessable_entity
  rescue ItchIo::Api::Error => e
    render_key_form(e.message)
  rescue *TEMPORARY_ERRORS => e
    render_key_form(unreachable(e))
  end

  private
    def store(import, project_ids: nil)
      _migration, code = import.store!(project_ids:)
      # The same session key as an onboarding link, so the code never appears in a URL.
      session[PartnerMigrationsController::SESSION_KEY] = code
    end

    def list_projects(selected_ids: @migration.parts.flat_map { |part| part.products.pluck("external_product_id") }.to_set)
      @projects = @import.projects(selected_ids:)
    end

    def load_import
      @migration = PartnerMigration.find_by_code(session[PartnerMigrationsController::SESSION_KEY])
      if @migration&.claimable? && @migration.oauth_application.uid == PartnerMigration::ITCH_IO_APPLICATION_UID && @migration.source_api_key.present?
        @import = ItchIo::Import.new(@migration.source_api_key)
      else
        render_key_form(EXPIRED_MESSAGE)
      end
    end

    def render_key_form(message)
      @error_message = message
      render :new, status: :unprocessable_entity
    end

    def unreachable(error)
      Rails.logger.info("itch.io import not started (#{error.class})")
      UNREACHABLE_MESSAGE
    end

    def hide_layouts
      @hide_layouts = true
    end

    def hide_from_search_results
      headers["X-Robots-Tag"] = "noindex"
    end
end
