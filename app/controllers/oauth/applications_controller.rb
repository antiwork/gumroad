# frozen_string_literal: true

class Oauth::ApplicationsController < Doorkeeper::ApplicationsController
  RESERVED_AGENT_APP_NAME_ERROR = "That application name is reserved."
  INVALID_APPLICATION_ERROR = "Invalid application parameters."
  INVALID_SIGNED_BLOB_ERROR = "The attached file is invalid or has expired."

  protect_from_forgery

  include CsrfTokenInjector
  include Impersonate
  include MobileAppWebView

  enable_mobile_app_web_view only: :edit

  before_action :authenticate_user!
  before_action :set_application_params, only: %i[create update]
  before_action :set_application, only: %i[edit update destroy]
  after_action :verify_authorized, except: %i[index new show]

  layout "inertia"

  def index
    redirect_to settings_advanced_path
  end

  def new
    redirect_to settings_advanced_path
  end

  def create
    @application = OauthApplication.new
    authorize([:settings, :authorized_applications, @application])
    return reject_application_params(settings_advanced_path, INVALID_APPLICATION_ERROR) unless @application_params
    return reject_application_params(settings_advanced_path, RESERVED_AGENT_APP_NAME_ERROR) if reserved_agent_application_name?

    @application.name = @application_params[:name]
    @application.redirect_uri = @application_params[:redirect_uri]
    @application.owner = current_seller
    @application.owner_type = "User"

    if params[:signed_blob_id].present?
      blob = resolve_signed_blob
      return redirect_to(settings_advanced_path, alert: INVALID_SIGNED_BLOB_ERROR) if blob.nil?

      @application.file.attach(blob)
    elsif params.has_key?(:signed_blob_id) && @application.file.attached?
      @application.file.purge
    end

    if @application.save
      redirect_to edit_oauth_application_path(@application.external_id), notice: "Application created."
    else
      redirect_to settings_advanced_path, alert: @application.errors.full_messages.to_sentence, inertia: { errors: { base: @application.errors.full_messages } }
    end
  end

  def show
    redirect_to edit_oauth_application_path(params[:id])
  end

  def edit
    set_meta_tag(title: "Update application")
    authorize([:settings, :authorized_applications, @application])

    settings_presenter = SettingsPresenter.new(pundit_user:)
    render inertia: "Oauth/Applications/Edit",
           props: settings_presenter.application_props(@application)
  end

  def update
    authorize([:settings, :authorized_applications, @application])
    return reject_application_params(edit_oauth_application_path(@application.external_id), INVALID_APPLICATION_ERROR) unless @application_params
    return reject_application_params(edit_oauth_application_path(@application.external_id), RESERVED_AGENT_APP_NAME_ERROR) if reserved_agent_application_name?

    @application.name = @application_params[:name] if @application_params[:name].present?
    @application.redirect_uri = @application_params[:redirect_uri] if @application_params[:redirect_uri].present?
    if params[:signed_blob_id].present?
      blob = resolve_signed_blob
      return redirect_to(edit_oauth_application_path(@application.external_id), alert: INVALID_SIGNED_BLOB_ERROR) if blob.nil?

      @application.file.attach(blob)
    elsif params.has_key?(:signed_blob_id) && @application.file.attached?
      @application.file.purge
    end

    if @application.save
      redirect_to edit_oauth_application_path(@application.external_id), notice: "Application updated."
    else
      redirect_to edit_oauth_application_path(@application.external_id),
                  alert: @application.errors.full_messages.to_sentence,
                  inertia: { errors: { base: @application.errors.full_messages } }
    end
  end

  def destroy
    authorize([:settings, :authorized_applications, @application])

    @application.mark_deleted!

    redirect_to settings_advanced_path, notice: "Application deleted."
  end

  private
    def set_application_params
      # Icon-only updates omit the application object.
      application = params.fetch(:oauth_application, {})
      @application_params = application.slice(:name, :redirect_uri, :affiliate_percent) if application.is_a?(ActionController::Parameters)
    end

    def set_application
      @application = current_seller.oauth_applications.alive.find_by_external_id(params[:id])
      return if @application.present?

      respond_to do |format|
        format.json do
          render json: { success: false,
                         message: "Application not found or you don't have the permissions to modify it.",
                         redirect_location: oauth_applications_url }
        end
        format.html do
          flash[:alert] = "Application not found or you don't have the permissions to modify it."
          redirect_to oauth_applications_url
        end
      end
    end

    # Ask the database, not Ruby. The adoption fingerprint matches `name` under utf8mb4_unicode_ci,
    # which folds full-width forms and ignores zero-width characters — so a name Ruby's casecmp?
    # considers different can still satisfy that fingerprint. Comparing with the same collation is
    # what makes this check and the fingerprint agree.
    def reserved_agent_application_name?
      name = @application_params[:name].to_s.strip
      return false if name.blank?

      OauthApplication.connection.select_value(
        OauthApplication.sanitize_sql_array(
          ["SELECT ? = ? COLLATE utf8mb4_unicode_ci", name, OauthApplication::FIRST_PARTY_AGENT_APP_NAME]
        )
      ) == 1
    end

    def reject_application_params(path, error)
      redirect_to path, alert: error, inertia: { errors: { base: [error] } }
    end

    # attach() resolves the raw string with ActiveStorage::Blob.find_signed!, which raises
    # InvalidSignature for a tampered or expired id — resolving here so the request redirects
    # instead of 500ing, and only a verified blob is attached.
    def resolve_signed_blob
      signed_blob_id = params[:signed_blob_id]
      signed_blob_id.is_a?(String) ? ActiveStorage::Blob.find_signed(signed_blob_id) : nil
    end
end
