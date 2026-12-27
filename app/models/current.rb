# frozen_string_literal: true

class Current < ActiveSupport::CurrentAttributes
  # buyer_currency_merchant_accounts memoizes seller_id => merchant account for the
  # buyer-currency display gate, so a page rendering many products of the same seller
  # resolves that seller's charging account once. Reset between requests by
  # CurrentAttributes, so a settings change is picked up on the next request.
  # default_offer_code_uses_left memoizes offer_code_id => whether a capped default code
  # still has uses, for the same reason: the check is a purchases aggregate, and one code
  # can be the default on many products of a page.
  # auto_apply_offer_codes memoizes user_id => the seller's shop-wide auto-apply code (or nil),
  # so a listing page resolves it once per seller instead of once per product.
  # analytics_pagination_deadline is the monotonic instant the analytics endpoints' composite
  # walks must stop by; it is request-scoped so the two walks in one referral request share one.
  # request_lookups memoizes pure per-request lookups (buyer IP => currency, currency => USD rate,
  # seller feature flags) that a storefront page would otherwise repeat for each of its hundreds
  # of product cards (gp#4844). See CurrencyHelper#request_lookup.
  # web_search_seconds_left is how much longer this page load may wait for slow Elasticsearch
  # searches. Nil means no limit (Sidekiq, consoles, requests that write). See WebSearchLimits.
  attribute :request_lookups, :admin_actor, :admin_token, :buyer_currency_merchant_accounts, :default_offer_code_uses_left, :auto_apply_offer_codes, :analytics_pagination_deadline, :web_search_seconds_left
end
