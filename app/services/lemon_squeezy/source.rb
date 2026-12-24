# frozen_string_literal: true

# What the import job asks Lemon Squeezy for while it copies a confirmed catalog (see
# PartnerMigration#source). A download link expires after an hour, so the catalog stores each file's
# API address, and `file` asks for the link and the filename just before the download.
class LemonSqueezy::Source
  def initialize(api_key)
    @api_key = api_key
  end

  def file(url)
    raise PartnerMigration::RemoteFileTransfer::Error, "The Lemon Squeezy API key is no longer stored. Start the import again." if api_key.blank?

    file = LemonSqueezy::Api.new(api_key).file(url)
    raise PartnerMigration::RemoteFileTransfer::Error, "Lemon Squeezy gave no download link for this file." if file[:url].blank?

    file
  rescue LemonSqueezy::Api::TemporaryError => e
    raise PartnerMigration::RemoteFileTransfer::TemporaryError, e.message
  rescue LemonSqueezy::Api::Error => e
    raise PartnerMigration::RemoteFileTransfer::Error, e.message
  end

  # The stored catalog already holds everything.
  def complete(attributes) = attributes

  # A file that cannot be downloaded fails its product.
  def partial_products? = false

  private
    attr_reader :api_key
end
