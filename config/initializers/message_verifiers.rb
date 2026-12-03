# frozen_string_literal: true

# Sign with SHA256; Rails' default (SHA1) stays as the fallback because product analytics script
# tokens never expire and live in sellers' own pages.
Rails.application.message_verifiers.prepend(digest: "SHA256")
