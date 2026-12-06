# Per-product refund approval hold

Status: draft spec (antiwork/gumroad-private#5420, answered "Build the gate"). No code yet.

## Problem
A seller can ask to approve refunds before they are issued. Today nothing in the product does this. `RefundPolicy` only sets a refund window (0/7/14/30/183 days). A buyer who invokes the seller's own published guarantee is refunded at once by support or by the buyer-facing flow, and the seller is told afterwards. A seller who published a 30 day guarantee still wants to see the refund first (a seller report of two same-day refunds under the store's own 30 day guarantee).

## Behaviour
- New boolean `refund_approval_required` on `refund_policies` (product level, default false). Only the seller sets it.
- When true, a refund request for that product that is not made by the seller creates a `RefundApprovalRequest` in `pending` and does NOT call `Purchase#refund_and_save!`.
  - Sources held: buyer refund request, Help Center / support-issued refund by a team member, API refund by a non-owner.
  - Sources never held: the seller's own refund, chargebacks and disputes, fraud refunds (`refund_for_fraud`), legal or compliance refunds, and a refund the seller approves.
- The seller gets an email and a dashboard row with Approve and Decline. Approve runs the existing refund with the original amount and reason. Decline closes the request and tells the buyer.
- Auto-expiry: if the seller does not answer in N days (proposed 3 business days, matching the support consultation rule), the request is approved if still inside the guarantee window, so a published promise is not broken by silence. Open question below.
- The buyer sees "Your refund request is waiting for the seller" and its date.

## Where it hooks in
- `ProductRefundPolicy` (or the base `RefundPolicy`): the flag and a `refund_approval_required?` reader.
- `Purchase::Refundable#refund!`: single entry for non-fraud refunds. Add a guard that returns a pending request when the flag is on and the actor is not the seller. `refund_and_save!` stays unchanged so approval and fraud paths call it directly.
- New model `RefundApprovalRequest` (purchase_id, seller_id, requested_by_id, amount_cents, reason, status, decided_at, expires_at).
- `Settings > Refund policy` (product edit page, `ProductEditPage.tsx`): a toggle. Note the settings page is read-only while `seller_refund_policy_disabled_for_all` is on, so the toggle ships behind its own flag.
- Admin: a visible banner on the purchase page for team members, so support sees why a refund is held.

## Open questions (need a product call)
1. Does the hold override a guarantee the listing publishes? If yes, the buyer's promise is only as fast as the seller. Proposed: yes, with the auto-expiry above.
2. Is N days right, and does expiry approve or decline?
3. Do team-member refunds respect the hold, or does support get an override with a required reason?
4. Per product, or also one account-wide default (`SellerRefundPolicy`)?

## Tests
- Hold on: non-seller refund creates a pending request, no Refund row, no processor call.
- Hold on: seller refund, fraud refund and chargeback go through.
- Approve issues exactly one refund; decline issues none; double approve is idempotent.
- Expiry job follows the chosen rule.
- Hold off: behaviour unchanged.

## Not in this PR
Migration, models, UI. They follow once the open questions are answered.
