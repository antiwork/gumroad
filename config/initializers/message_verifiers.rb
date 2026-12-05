# frozen_string_literal: true

# Sign with SHA256 and keep accepting SHA1 for good: product analytics script tokens never expire
# and live in sellers' own pages. Active Record signed IDs already use SHA256 under Rails' legacy
# options, so they keep those.
Rails.application.message_verifiers.prepend { |salt| { digest: "SHA256" } unless salt == "active_record/signed_id" }
