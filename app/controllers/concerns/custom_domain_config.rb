# frozen_string_literal: true

module CustomDomainConfig
  extend ActiveSupport::Concern

  include PageMeta::Base

  def user_by_domain(host)
    user_by_subdomain(host) || user_by_custom_domain(host)
  end

  def set_user_and_custom_domain_config
    if GumroadDomainConstraint.matches?(request)
      set_user
    else
      set_user_by_domain

      set_meta_tag(title: @user.try(:name_or_username))
      if (content = facebook_domain_verification_content(@user))
        set_meta_tag(name: "facebook-domain-verification", content:)
      end
      if (content = google_domain_verification_content(@user))
        set_meta_tag(name: "google-site-verification", content:)
      end

      @body_class = "custom-domain"
    end

    set_analytics_meta_tags if @user.present?
  end

  # The custom-HTML wrapper builds its own <head>, so it can't rely on
  # set_meta_tag — both render sites read these to stay in sync.
  def facebook_domain_verification_content(user)
    return unless user&.enable_verify_domain_third_party_services?

    verification_content(user.facebook_meta_tag)
  end

  def google_domain_verification_content(user)
    return unless user&.enable_verify_domain_third_party_services?

    verification_content(user.google_meta_tag)
  end

  private
    # Both meta tag validations (app/modules/user/validations.rb) accept either quote style
    # and nothing but the one tag, so the content attribute is the only quoted pair left to read.
    def verification_content(tag)
      return if tag.blank?

      tag[/content=(["'])([^"']+)\1/, 2]
    end

    def user_by_subdomain(host)
      @_user_by_subdomain ||= Subdomain.find_seller_by_hostname(host)
    end

    def user_by_custom_domain(host)
      CustomDomain.find_by_host(host).try(:user)
    end

    def set_user
      if params[:username]
        @user = User.find_by(username: params[:username]) ||
          User.find_by(external_id: params[:username]) ||
          UsernameRedirect.find_seller(params[:username])
      end

      error_if_user_not_found(@user)
    end

    def set_user_by_domain
      @user = user_by_domain(request.host)

      error_if_user_not_found(@user)
    end

    def error_if_user_not_found(user)
      unless user && user.account_active? && user.try(:username)
        respond_to do |format|
          format.html { e404 }
          format.json { return e404_json }
          format.xml  { return e404_xml }
          format.any  { e404 }
        end
      end
    end
end
