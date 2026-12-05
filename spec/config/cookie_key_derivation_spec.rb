# frozen_string_literal: true

require "spec_helper"

describe "encrypted cookie key derivation" do
  # Writes the cookie the way a jar whose key generator used hash_digest_class would have.
  def encrypted_cookie(hash_digest_class)
    key_generator = ActiveSupport::KeyGenerator.new(Rails.application.secret_key_base, iterations: 1000, hash_digest_class:)
    env = Rails.application.env_config.merge("action_dispatch.key_generator" => ActiveSupport::CachingKeyGenerator.new(key_generator))
    jar = ActionDispatch::Request.new(env).cookie_jar
    jar.encrypted[:current_seller_id] = "42"
    jar[:current_seller_id]
  end

  def read_current_seller_id(cookie)
    env = Rails.application.env_config.merge("HTTP_COOKIE" => "current_seller_id=#{CGI.escape(cookie)}")
    ActionDispatch::Request.new(env).cookie_jar.encrypted[:current_seller_id]
  end

  it "reads cookies encrypted under the SHA256-derived key" do
    expect(read_current_seller_id(encrypted_cookie(OpenSSL::Digest::SHA256))).to eq("42")
  end

  it "ignores cookies encrypted under the SHA1-derived key" do
    expect(read_current_seller_id(encrypted_cookie(OpenSSL::Digest::SHA1))).to be_nil
  end
end
