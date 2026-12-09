# Per-product refund approval hold

Status: accepted. Decided in antiwork/gumroad-private#5420 ("Build the gate") and built in the code PR. The spec-only PR #9404 was closed on Gianfranco's call: there is no separate spec PR, and the four open questions are answered here as shipped.

## Problem

A seller can ask to approve refunds before they are issued. Today nothing in the product does this: `RefundPolicy` only sets a refund window (0/7/14/30/183 days). A buyer who invokes the seller's own published guarantee is refunded at once by support, and the seller is told afterwards. A seller who published a 30 day guarantee still wants to see the refund first. Measured case (gp#5420): two sales refunded by support the same day under the store's own 30 day guarantee.

## Behaviour as built

- New boolean `refund_policies.refund_approval_required` (default false, null false), per product. It applies only when the product uses its own refund policy (`product_refund_policy_enabled?`); there is no account-wide default on `SellerRefundPolicy`.
- The seller turns it on with one switch in the product editor's Refund policy section: "Ask me before support refunds a sale".
- A support refund on such a product, while the seller has not answered, returns HTTP 409 `{success: false, held_for_seller_approval: true, refund_request_id, respond_by, message}` and issues no refund. It opens a `PurchaseRefundRequest` (reason `other`, message = support's reason), which emails the seller and the buyer through the existing refund-request flow.
- The seller approves by refunding from the sale page. There is no decline button, same as today's request flow.
- Silence approves: once the request is escalated or past its deadline, the admin refund goes through as before, and the policy window check still applies unless `force`.
- `override_approval_hold=true` skips the hold and is logged. `force` does NOT skip it.
- If no request can be opened (no_refunds policy, partly refunded, and so on), the 409 names the reason and `override_approval_hold`.
- Never held: seller-side refunds (`ProcessRefund`, API v2 with the seller's token), fraud refunds, chargebacks, `refund_taxes`.

## The four open questions, answered

1. **Does the hold override a guarantee the listing publishes?** Yes. The seller's own switch wins over the promise it published, and the deadline below keeps the promise honest.
2. **How long, and what happens at expiry?** Two business days, not three. It reuses `PurchaseRefundRequest::ESCALATION_BUSINESS_DAYS` so there is one clock in the product rather than two. At expiry the request escalates to support, which may then refund inside the policy window; outside the window it stays refused.
3. **Do support refunds respect the hold?** Yes, unless support passes `override_approval_hold`. The reason on the refund does not lift the hold; the explicit override does, because it is logged and auditable.
4. **Per product or per account?** Per product only. A seller with one sensitive product does not have to hold every refund on the account.

## Where it hooks in

- `PurchaseRefundRequest.seller_approval_required?(purchase)` reads the product's live policy.
- `PurchaseRefundRequest.awaiting_seller_approval?(purchase)` is the guard: true while the seller has not answered, false once the request escalated or its deadline passed.
- `Api::Internal::Admin::PurchasesController#refund` consults the guard before any processor call and renders the 409.
- `PurchaseRefundRequest.flow_enabled?(purchase)` = `buyer_refund_requests` flag OR the hold. It replaces the bare flag check in the seller mailer, buyer mailer, escalation job, refund-requests controller and status page, so the request flow works for a held product even where the buyer flow is off. The receipt footer link stays flag-only: buyers see nothing new unless the hold applies.
- `product_presenter`, `bundle_presenter`, `link_policy` and `bundles/product_controller` carry `refund_approval_required` through to the editor.

## Rollout

- One migration adds a boolean column with a default, instant on MySQL 8.
- Off for every product until a seller turns it on. The request flow is behind `buyer_refund_requests`, which is off in production.
- After merge: turn the hold on for the asking seller's products on request, and tell the support lane about the 409 and `override_approval_hold`.

## Not in this PR

A decline button for the seller, and a banner on the admin purchase page explaining why a refund is held. The 409 message carries the explanation for now.

## Tests

- Admin refund on a held product returns 409 and creates no refund; with `override_approval_hold` it refunds; after escalation it refunds.
- `awaiting_seller_approval?` is false for a product without the switch, false once escalated or past the deadline.
- `flow_enabled?` is true for a held product with the buyer flag off.
- The editor saves the switch both on and off.
- The escalation job and both refund-request mailers behave for a held product with the flag off.
