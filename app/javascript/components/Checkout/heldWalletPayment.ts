import { getStripePaymentElementAmount, getTotalPrice, State } from "$app/components/Checkout/payment";
import { needsWithdrawalConsent } from "$app/components/Checkout/withdrawalConsent";

// A payment tokenized through the Payment Element (a wallet sheet, or a pane like UPI that
// collects the billing address itself), held back from submission because applying the
// pane/sheet's billing address changed checkout's tax location. The new location invalidates
// the surcharges quote, so the server may now calculate a different tax-inclusive total than
// the one the buyer saw when approving.
// `approvedAmount` is the Payment Element amount at the moment the buyer approved — the number
// shown inside the wallet sheet. `approvedTotal` is checkout's own tax-inclusive USD total at
// that same moment. Both are recorded because on the method-forced surface (UPI, iDEAL, ...)
// the element amount is a server-rendered constant that cannot move when taxes are
// recalculated — comparing it alone would wave through a total the buyer never saw. The
// checkout total is the tax-sensitive number there.
export type HeldWalletPayment<PaymentMethod> = {
  paymentMethod: PaymentMethod;
  approvedAmount: number | null;
  approvedTotal: number | null;
};

export type HeldWalletPaymentResolution<PaymentMethod> =
  // Surcharges are still reloading for the new tax location — keep holding.
  | { type: "wait" }
  | { type: "confirm-delivery" }
  // The recalculated total matches what the wallet sheet showed — safe to submit the held payment.
  | { type: "continue"; paymentMethod: PaymentMethod }
  // The recalculated total differs from (or could not be verified against) the approved one.
  // The buyer must re-confirm on the wallet sheet, which will now show the updated total —
  // charging a total the buyer never saw is not an option.
  | { type: "re-confirm" }
  // The submission was cancelled or failed elsewhere while holding — drop the held payment.
  | { type: "abort" };

// Decides what to do with a held wallet payment as checkout state settles. Pure so the
// wait/continue/re-confirm lifecycle can be unit-tested without rendering the checkout;
// PaymentForm.tsx re-runs this from an effect whenever surcharges or the submission status change.
export const resolveHeldWalletPayment = <PaymentMethod>(
  state: State,
  held: HeldWalletPayment<PaymentMethod>,
): HeldWalletPaymentResolution<PaymentMethod> => {
  if (state.status.type !== "starting") return { type: "abort" };
  if (state.surcharges.type === "pending" || state.surcharges.type === "loading") return { type: "wait" };
  // Surcharges failed to reload: the recalculated total is unknowable, so the approved and
  // submitted totals can't be shown to agree — treat it like a mismatch and re-confirm.
  if (state.surcharges.type === "error") return { type: "re-confirm" };
  if (needsWithdrawalConsent(state)) return { type: "confirm-delivery" };
  const amount = getStripePaymentElementAmount(state);
  // Both recorded numbers must still match. The element amount catches lanes where the mount
  // amount tracks the recalculated total; the checkout total catches the method-forced surface,
  // where the element amount is a fixed server-rendered constant and only checkout's own
  // tax-inclusive total moves when the adopted address changes the tax.
  return amount === held.approvedAmount && getTotalPrice(state) === held.approvedTotal
    ? { type: "continue", paymentMethod: held.paymentMethod }
    : { type: "re-confirm" };
};
