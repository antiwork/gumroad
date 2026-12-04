# frozen_string_literal: true

# SHA256 becomes the signing digest and SHA1 stays accepted for good: product analytics script tokens
# never expire and live in sellers' own pages. Active Record signed IDs already use SHA256 under
# Rails' legacy options, so they keep those.
Rails.application.message_verifiers.prepend { |salt| { digest: "SHA256" } unless salt == "active_record/signed_id" }
# Until every host can verify SHA256, keep signing with SHA1. Remove once this is deployed everywhere.
Rails.application.message_verifiers.transitional = true
