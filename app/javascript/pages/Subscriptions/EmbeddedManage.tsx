import { Minus, Plus } from "@boxicons/react";
import { router, usePage } from "@inertiajs/react";
import { addMonths } from "date-fns";
import { capitalize } from "lodash-es";
import * as React from "react";
import { flushSync } from "react-dom";

import { useManagedSubscription } from "$app/pages/Subscriptions/Manage";
import { every, getOnlyDifference, type Plan, seats } from "$app/pages/Subscriptions/plans";
import { cast } from "$app/utils/cast";
import { classNames } from "$app/utils/classNames";
import { formatUSDCentsWithExpandedCurrencySymbol } from "$app/utils/currency";
import { formatRecurrence, numberOfMonthsInRecurrence, recurrenceNames } from "$app/utils/recurringPricing";

import { Button } from "$app/components/Button";
import { useFrameAppearance } from "$app/components/Checkout/appearance";
import { CheckoutThemeProvider, useCheckoutAppearance } from "$app/components/Checkout/checkoutTheme";
import { StripeElementsProvider } from "$app/components/Checkout/CreditCardInput";
import {
  EmbeddedCheckoutFrame,
  tellParentOfMembership,
  useHoldsBackReady,
} from "$app/components/Checkout/EmbeddedCheckoutFrame";
import { ManageRow } from "$app/components/Checkout/ManageRow";
import {
  getErrors,
  isProcessing,
  isSubmitDisabled,
  requiresPayment,
  type State,
  StateContext,
  useState,
} from "$app/components/Checkout/payment";
import {
  CardSetupSecurityCheckProvider,
  CreditCardContent,
  SharedInputs,
  useFocusOnInvalidField,
  useSecurityCheck,
  useStartPayment,
} from "$app/components/Checkout/PaymentForm";
import { NumberInput } from "$app/components/NumberInput";
import { ConfigurationSelector, getMaxQuantity } from "$app/components/Product/ConfigurationSelector";
import { Skeleton } from "$app/components/Skeleton";
import { Alert } from "$app/components/ui/Alert";
import { Card } from "$app/components/ui/Card";
import { Input } from "$app/components/ui/Input";
import { InputGroup } from "$app/components/ui/InputGroup";
import { useOnChange } from "$app/components/useOnChange";
import { useOriginalLocation } from "$app/components/useOriginalLocation";
import { RecaptchaDisclosure } from "$app/components/useRecaptcha";
import { useRunOnce } from "$app/components/useRunOnce";

type Managed = ReturnType<typeof useManagedSubscription>;
type Refusal = { message: string; html: boolean };

const formatDay = (date: Date) =>
  date.toLocaleDateString(undefined, { day: "numeric", month: "short", year: "numeric" });

const getMethod = (state: State) => {
  if (!requiresPayment(state)) return "none";
  if (state.paymentMethod === "paypal" && state.savedPayPal) return "paypal";
  return state.usingSavedCard ? "saved card" : "new card";
};

const getPlans = ({ product, subscription, recurrence, configuration: { selection } }: Managed) => {
  const getName = (optionId: string | null) => product.options.find(({ id }) => id === optionId)?.name ?? null;
  const current: Plan = { ...subscription, name: getName(subscription.option_id) };
  const chosen: Plan = {
    option_id: selection.optionId,
    name: getName(selection.optionId),
    recurrence,
    quantity: selection.quantity,
  };
  return { current, chosen };
};

/** Whether the buyer can choose more than seats and card. Installments keep the plan they were sold with. */
const hasPlanChoices = ({ product, subscription }: Managed) =>
  !subscription.is_installment_plan &&
  (product.options.length > 1 ||
    product.recurrences.length > 1 ||
    !!product.pwyw ||
    !!product.options.find(({ id }) => id === subscription.option_id)?.is_pwyw);

/** The words for the buyer's choice. The sums come from `useManagedSubscription`, and today's total from the server. */
const describeChange = (managed: Managed, method: ReturnType<typeof getMethod>) => {
  const { product, subscription, subscriptionEntity, recurrence, amountDueToday, totalPrice } = managed;
  const { current, chosen } = getPlans(managed);
  const paid = totalPrice === null ? "" : formatUSDCentsWithExpandedCurrencySymbol(totalPrice);
  const takesBack = managed.takesBackChange;
  const samePlan = managed.samePlanAndPrice || managed.isScheduledPlan;
  const change = getOnlyDifference(chosen, current);
  const kept = getOnlyDifference(current, (takesBack && managed.scheduledChange) || chosen)?.kept ?? "what you have";
  const changesSeats = chosen.quantity !== current.quantity;
  const addsCard = method === "new card";
  const unchanged = samePlan && !takesBack && !managed.asksMember && !addsCard && amountDueToday === 0;
  const onlyCardChanges =
    (!hasPlanChoices(managed) && !product.is_multiseat_license) || subscription.payment_method_update_required;

  const nextPayment =
    amountDueToday > 0
      ? // The buyer may open the email on another day.
        managed.asksMember
        ? null
        : formatDay(addMonths(new Date(), numberOfMonthsInRecurrence(recurrence)))
      : managed.isFutureEndDate
        ? managed.formattedSubscriptionEndDate
        : null;
  // A membership with a fixed length bills no more after its last payment.
  const chargesLeft =
    managed.remainingCharges === null ? null : managed.remainingCharges - (amountDueToday > 0 ? 1 : 0);

  const unused = subscription.prorated_discount_price_cents;
  const period = { monthly: "month", yearly: "year", quarterly: null, biannually: null, every_two_years: null }[
    recurrence
  ];
  const formatPayment = (cents: number) =>
    `${managed.formatPlanPrice(cents)} ${formatRecurrence(recurrence, subscription.is_single_charge)}${managed.addsTaxToPrice ? " plus tax" : ""}`;
  const keepsIfConfirmed = managed.asksMember && takesBack && !managed.restartable;
  let note: string | null = null;
  // The button only sends the email. The rest of the words are about a change that the button makes.
  if (keepsIfConfirmed) note = `You keep ${kept} only if you confirm.`;
  else if (managed.asksMember) {
    if (managed.regularPrice > managed.price)
      note = `When your discount ends, you pay ${formatPayment(managed.regularPrice)}.`;
  } else if (managed.discountNotice) note = managed.discountNotice.trim();
  else if (amountDueToday > 0)
    note = `A new ${period ?? "billing period"} starts today.${
      managed.price - unused === amountDueToday && unused > 0
        ? ` ${managed.formatPlanPrice(unused)} off for unused time.`
        : ""
    }`;
  else if (subscription.is_in_free_trial) note = "Your free trial ends then.";
  else if (managed.deferredToRenewal) note = `You keep ${kept} until then.`;
  else if (chargesLeft !== null) note = `${chargesLeft || "No"} ${chargesLeft === 1 ? "payment" : "payments"} left.`;
  else if (managed.renewalPrice > 0 && !unchanged) note = `Renews ${every(recurrence)} until you cancel.`;

  let label: string | null = `Change ${subscriptionEntity}`;
  let done = "Your new card is saved.";
  if (managed.asksMember) label = managed.payLabel;
  else if (amountDueToday > 0) {
    label = `Pay ${paid}`.trim();
    done = `You paid ${paid}.${changesSeats ? ` You have ${seats(chosen.quantity)} now.` : ""}`;
  } else if (takesBack) {
    label = `Keep ${kept}`;
    done = `Saved. You keep ${kept}.`;
  } else if (!samePlan) {
    if (change) label = `Change to ${change.name}`;
    done = "Saved.";
  } else if (addsCard || onlyCardChanges) label = method === "none" ? null : "Save card";

  if (unchanged && label) {
    // Why the button is off. Above "Save card", "This change is already saved." would read as the card.
    const reason =
      managed.isScheduledPlan && label !== "Save card" ? "This change is already saved." : "No changes to save yet.";
    note = note ? `${note} ${reason}` : reason;
  }

  return {
    label,
    done,
    note,
    noteStandsOut: keepsIfConfirmed,
    nextPayment,
    renewal: chargesLeft !== 0 && managed.renewalPrice > 0 ? formatPayment(managed.renewalPrice) : null,
    unchanged,
  };
};

/** One card whose parts are divided by its own lines. Where the app around is the card, a line between the parts is enough. */
const Parts = ({ children }: { children: React.ReactNode }) =>
  useCheckoutAppearance()?.compact ? (
    <div className="grid gap-[var(--gridRowSpacing,1rem)]">{children}</div>
  ) : (
    <Card>{children}</Card>
  );

const Part = ({ hidden = false, children }: { hidden?: boolean; children: React.ReactNode }) => (
  <div
    className={classNames(
      "grid gap-[var(--gridRowSpacing,1rem)]",
      useCheckoutAppearance()?.compact
        ? "border-border not-first:border-t not-first:pt-[var(--gridRowSpacing,1rem)]"
        : "p-4",
      hidden && "hidden",
    )}
  >
    {children}
  </div>
);

const steps = [
  { label: "Fewer seats", by: -1, side: "left-0", Icon: Minus },
  { label: "More seats", by: 1, side: "right-0", Icon: Plus },
];

const SeatStepper = ({
  value,
  max,
  disabled,
  onChange,
}: {
  value: number;
  max: number | null;
  disabled: boolean;
  onChange: (value: number) => void;
}) => {
  const [empty, setEmpty] = React.useState(false);
  const change = (seats: number | null) => {
    setEmpty(!seats);
    if (seats) onChange(max === null ? seats : Math.min(seats, max));
  };

  return (
    <InputGroup className="w-40 shrink-0 font-semibold">
      <NumberInput value={empty ? null : value} onChange={change}>
        {(props) => (
          <Input
            type="number"
            aria-label="Seats"
            min={1}
            max={max ?? undefined}
            disabled={disabled}
            className="[appearance:textfield] px-12 text-center font-semibold [&::-webkit-inner-spin-button]:appearance-none"
            onBlur={() => setEmpty(false)}
            {...props}
          />
        )}
      </NumberInput>
      {steps.map(({ label, by, side, Icon }) => (
        <button
          key={label}
          type="button"
          // The number itself takes the arrow keys. These two are for a pointer, and leave the focus where it is.
          tabIndex={-1}
          onMouseDown={(evt) => evt.preventDefault()}
          aria-label={label}
          className={classNames(
            "absolute inset-y-0 grid w-12 cursor-pointer place-items-center all-unset disabled:cursor-not-allowed disabled:opacity-30",
            side,
          )}
          disabled={disabled || value + by < 1 || (by > 0 && max !== null && value >= max)}
          onClick={() => change(value + by)}
        >
          <Icon className="size-5" />
        </button>
      ))}
    </InputGroup>
  );
};

/** The saved PayPal account stays until the buyer wants a card. A frame has no way to add another account. */
const SavedPayPalRow = ({ usesPayPal }: { usesPayPal: boolean }) => {
  const [state, dispatch] = useState();

  React.useEffect(() => {
    if (state.status.type === "starting" && usesPayPal)
      dispatch({ type: "set-payment-method", paymentMethod: { type: "saved" } });
  }, [state.status.type]);

  return (
    <ManageRow
      title={usesPayPal ? "PayPal" : "New card"}
      detail={usesPayPal ? state.savedPayPal?.visual : "Replaces PayPal"}
    >
      <Button
        size="sm"
        className="min-h-11 px-4"
        disabled={isProcessing(state)}
        onClick={() => dispatch({ type: "set-value", paymentMethod: usesPayPal ? "card" : "paypal" })}
      >
        {usesPayPal ? "Use a card" : "Keep PayPal"}
      </Button>
    </ManageRow>
  );
};

const Notice = ({
  managed,
  done,
  price,
}: {
  managed: Managed;
  done: string | null;
  price: string | null | undefined;
}) => {
  const { product, subscription, subscriptionEntity, used_card, used_paypal, formattedSubscriptionEndDate } = managed;
  const kept = product.is_multiseat_license ? seats(subscription.quantity) : `your ${subscriptionEntity}`;

  let fact = managed.scheduledNotice;
  if (done) fact = `${done} ${managed.scheduledNotice ?? ""}`.trim();
  else if (used_paypal && !used_paypal.usable)
    fact = `Your PayPal account${used_paypal.visual ? ` (${used_paypal.visual})` : ""} can't be used here any more. Add a card.`;
  else if (subscription.payment_method_confirmation_pending)
    fact = "Your bank is still confirming your card. You keep access, and renewals resume after that.";
  else if (subscription.payment_method_update_required)
    fact = "Renewals are paused. You keep access. Change your card to resume.";
  else if (subscription.is_gift && !used_card && !used_paypal)
    fact = `Your gift is paid until ${formattedSubscriptionEndDate}. Add a card to keep it.`;
  else if (subscription.pending_cancellation)
    fact = `Cancelled. You keep ${kept} until ${formattedSubscriptionEndDate}.`;
  else if (!subscription.alive) fact = `Your ${subscriptionEntity} has ended.`;

  return (
    <>
      {subscription.alive && subscription.is_overdue_for_charge ? (
        <Alert variant="danger">{`A payment is due. Pay now to keep your ${subscriptionEntity}.`}</Alert>
      ) : null}
      {fact || price ? (
        <div role="status" className="grid gap-1 text-sm leading-snug">
          {fact ? <p>{fact}</p> : null}
          {price ? <p>{price}</p> : null}
        </div>
      ) : null}
    </>
  );
};

const Bill = ({
  managed,
  words,
  asked,
  noteId,
}: {
  managed: Managed;
  words: ReturnType<typeof describeChange>;
  asked: string | null;
  noteId: string;
}) => {
  const { totalPrice, vat } = managed;
  const loading = totalPrice === null;

  return (
    <div role="status" aria-busy={loading} className="grid gap-1 leading-snug">
      <div className="flex items-baseline justify-between gap-4">
        <span>
          <span className="align-baseline font-semibold">
            {managed.asksMember ? `Due if you ${managed.restartable ? "restart" : "confirm"} today` : "Due today"}
          </span>
          {vat > 0 ? (
            <span className="align-baseline text-sm text-muted">{`${managed.asksMember ? ", including" : " with"} ${formatUSDCentsWithExpandedCurrencySymbol(vat)} tax`}</span>
          ) : null}
        </span>
        {loading ? (
          <Skeleton className="h-3 w-16" />
        ) : (
          <span className="shrink-0 font-semibold">{formatUSDCentsWithExpandedCurrencySymbol(totalPrice)}</span>
        )}
      </div>
      {words.renewal ? (
        <div className="flex items-baseline justify-between gap-4 text-sm text-muted">
          <span>{words.nextPayment ? `From ${words.nextPayment}` : "After that"}</span>
          {loading ? <Skeleton className="h-3 w-26" /> : <span>{words.renewal}</span>}
        </div>
      ) : null}
      {/* Room for the longest note, so that the page keeps its height while the buyer steps through the numbers. */}
      <p
        id={noteId}
        className={classNames(
          "min-h-[2lh] text-sm text-pretty @[25rem]:min-h-[1lh]",
          asked || words.noteStandsOut ? "mt-3" : "text-muted",
        )}
      >
        {asked ?? (loading ? null : words.note)}
      </p>
    </div>
  );
};

const CancelStep = ({
  managed,
  headingRef,
  onKeep,
}: {
  managed: Managed;
  headingRef: React.RefObject<HTMLHeadingElement>;
  onKeep: () => void;
}) => {
  const { product, subscription, subscriptionEntity, unsubscribe, unsubscribing, offer, acceptOffer, acceptingOffer } =
    managed;
  const busy = unsubscribing || acceptingOffer;
  // What the member pressed on when the server refused it.
  const [refusedTerms, setRefusedTerms] = React.useState<string | null>(null);
  let refusal = "This offer is no longer available.";
  if (offer) {
    refusal =
      offer.terms === refusedTerms
        ? "We couldn't save this. Please try again."
        : "This offer just changed. Check it and try again.";
  }
  const offerGone = refusedTerms !== null && !offer;
  const keepButton = (
    <Button disabled={busy} onClick={onKeep}>
      {offer ? "Back" : `Keep ${subscriptionEntity}`}
    </Button>
  );

  return (
    <>
      <div className="grid gap-1 leading-snug">
        <h2 ref={headingRef} tabIndex={-1} className="text-base font-semibold outline-none">
          {`Cancel your ${subscriptionEntity}?`}
        </h2>
        <p className="text-sm">
          {subscription.is_overdue_for_charge
            ? "It ends today and you pay nothing more."
            : `You keep ${product.is_multiseat_license ? seats(subscription.quantity) : `your ${subscriptionEntity}`} until ${managed.formattedSubscriptionEndDate} and pay nothing more.`}
        </p>
        {offer ? <p className="text-sm">{offer.terms}</p> : null}
      </div>
      {refusedTerms === null ? null : <Alert variant="danger">{refusal}</Alert>}
      {offer ? (
        <Button
          color="primary"
          disabled={busy}
          onClick={() => {
            setRefusedTerms(null);
            acceptOffer(() => setRefusedTerms(offer.terms));
          }}
        >
          {acceptingOffer ? "Saving..." : offer.label}
        </Button>
      ) : null}
      {/* It takes the place of the offer's button, so that a second press there doesn't cancel. */}
      {offerGone ? keepButton : null}
      <Button color={offer ? undefined : "primary"} disabled={busy} onClick={unsubscribe}>
        {unsubscribing ? "Cancelling..." : `Cancel ${subscriptionEntity}`}
      </Button>
      {offerGone ? null : keepButton}
    </>
  );
};

const ManageFields = ({
  managed,
  words,
  startsWithCancel,
  done,
  asked,
  error,
  finished,
  onError,
}: {
  managed: Managed;
  words: ReturnType<typeof describeChange>;
  startsWithCancel: boolean;
  done: string | null;
  asked: string | null;
  error: Refusal | null;
  finished: boolean;
  onError: (error: Refusal | null) => void;
}) => {
  const { product, subscription, subscriptionEntity, configuration } = managed;
  const { selection, setSelection } = configuration;
  const [state, dispatch] = useState();
  const formRef = React.useRef<HTMLDivElement>(null);
  const cancelRef = React.useRef<HTMLButtonElement>(null);
  const cancelHeadingRef = React.useRef<HTMLHeadingElement>(null);
  const noteId = React.useId();
  const canCancel = !managed.restartable && !subscription.is_installment_plan;
  const [cancelling, setCancelling] = React.useState(canCancel && startsWithCancel);
  // The focus follows a press only. A page that opens at the question leaves it with the app around the frame.
  const showCancelStep = (shown: boolean) => {
    flushSync(() => setCancelling(shown));
    (shown ? cancelHeadingRef : cancelRef).current?.focus();
  };
  // The seller's app knows its buyer, so the contact fields come only with a new card or when one is missing.
  const [asksContact, setAsksContact] = React.useState(false);
  if (!asksContact && getErrors(state).size > 0) setAsksContact(true);

  const method = getMethod(state);
  useStartPayment();
  useFocusOnInvalidField(formRef);
  const { cardSetup, containers } = useSecurityCheck(method === "none", (message) => onError({ message, html: false }));
  const totalFailed = state.surcharges.type === "error";
  useHoldsBackReady(!cancelling && managed.totalPrice === null && !totalFailed);

  const option = configuration.product.options.find(({ id }) => id === subscription.option_id);
  const planName = option?.name ?? capitalize(subscriptionEntity);
  const seatPrice = managed.price / selection.quantity;
  const seatsLeft = getMaxQuantity(
    configuration.product,
    product.options.find(({ id }) => id === selection.optionId) ?? null,
  );
  const choosesPlan = hasPlanChoices(managed);

  return (
    <div ref={formRef}>
      <Parts>
        <Part>
          <div className="flex justify-between gap-4 leading-snug">
            <div className="grid gap-0.5">
              <h2 className="text-base leading-snug font-semibold" dir="auto">
                {product.name}
              </h2>
              <span className="text-sm text-muted">
                {subscription.quantity > 1 ? `${subscription.quantity} × ${planName}` : planName}
              </span>
            </div>
            <div className="grid gap-0.5 text-right whitespace-nowrap">
              <span className="font-semibold">{managed.formatPlanPrice(subscription.price)}</span>
              <span className="text-sm text-muted">{recurrenceNames[subscription.recurrence]}</span>
            </div>
          </div>
        </Part>
        <Part hidden={cancelling}>
          <Notice
            managed={managed}
            done={done}
            // Where the buyer has a choice, the price that they still pay stands with their tier.
            price={managed.warning ?? (choosesPlan ? null : option?.status)}
          />
          {choosesPlan ? (
            <ConfigurationSelector
              {...configuration}
              product={{ ...configuration.product, is_multiseat_license: false }}
              layout="rows"
              formatPrice={managed.formatPlanPrice}
            />
          ) : null}
          {product.is_multiseat_license ? (
            <ManageRow
              title="Seats"
              detail={Number.isInteger(seatPrice) ? `${managed.formatPlanPrice(seatPrice)} each` : null}
            >
              <SeatStepper
                value={selection.quantity}
                // The seats that the buyer has are taken, not left.
                max={seatsLeft === null ? null : Math.max(seatsLeft, subscription.quantity)}
                disabled={isProcessing(state)}
                onChange={(quantity) => setSelection({ ...selection, quantity })}
              />
            </ManageRow>
          ) : null}
          {method !== "none" && state.savedPayPal ? <SavedPayPalRow usesPayPal={method === "paypal"} /> : null}
          {method === "saved card" || method === "new card" ? (
            <CardSetupSecurityCheckProvider value={cardSetup}>
              <StripeElementsProvider>
                <CreditCardContent savedCardAsRow />
              </StripeElementsProvider>
            </CardSetupSecurityCheckProvider>
          ) : null}
          {method === "new card" || asksContact ? <SharedInputs /> : null}
        </Part>
        <Part hidden={cancelling}>
          <Bill managed={managed} words={words} asked={asked} noteId={noteId} />
          {error ? (
            <Alert variant="danger">
              {error.html ? <div dangerouslySetInnerHTML={{ __html: error.message }} /> : error.message}
            </Alert>
          ) : null}
          {words.label ? (
            <Button
              color={asked ? undefined : "primary"}
              aria-describedby={noteId}
              // A press after a failed total asks for it again, and saves nothing.
              disabled={(words.unchanged && !totalFailed) || finished || isSubmitDisabled(state)}
              onClick={() => {
                onError(null);
                dispatch({ type: "offer" });
              }}
            >
              {finished || isProcessing(state)
                ? "Processing..."
                : totalFailed
                  ? "Try again"
                  : asked
                    ? "Email the link again"
                    : words.label}
            </Button>
          ) : null}
          {canCancel ? (
            <Button ref={cancelRef} disabled={finished || isProcessing(state)} onClick={() => showCancelStep(true)}>
              {`Cancel ${subscriptionEntity}`}
            </Button>
          ) : null}
          {state.recaptchaKey === null ? null : <RecaptchaDisclosure className="text-center" />}
        </Part>
        {cancelling ? (
          <Part>
            <CancelStep managed={managed} headingRef={cancelHeadingRef} onKeep={() => showCancelStep(false)} />
          </Part>
        ) : null}
      </Parts>
      {containers}
    </div>
  );
};

const ManageForm = ({
  quantity,
  noun,
  startsWithCancel,
  done,
  onDone,
  onOfferTaken,
}: {
  quantity: number | null;
  noun: string;
  startsWithCancel: boolean;
  done: string | null;
  onDone: (done: string) => void;
  onOfferTaken: (done: string) => void;
}) => {
  const [error, setError] = React.useState<Refusal | null>(null);
  const [asked, setAsked] = React.useState<string | null>(null);
  const [finished, setFinished] = React.useState(false);
  const managed = useManagedSubscription({
    frame: { quantity, noun },
    onDone: () => {
      setFinished(true);
      onDone(words.done);
    },
    onOfferTaken,
    onAsked: (message) => {
      setAsked(message);
      tellParentOfMembership("confirmation_sent");
    },
    onError: (message, { html = false, expired = false, cardRefused = false } = {}) => {
      if (expired) router.reload();
      // The server always says "membership".
      else if (!cardRefused)
        setError({ message: message.replace(/ membership\b/gu, ` ${managed.subscriptionEntity}`), html });
    },
  });
  const words = describeChange(managed, getMethod(managed.reducer[0]));
  // What was refused is not what the buyer chooses now.
  React.useEffect(() => {
    setError(null);
    setAsked(null);
  }, [managed.configuration.selection]);

  return (
    <StateContext.Provider value={managed.reducer}>
      <ManageFields
        managed={managed}
        words={words}
        startsWithCancel={startsWithCancel}
        done={done}
        asked={asked}
        error={error}
        finished={finished}
        onError={setError}
      />
    </StateContext.Provider>
  );
};

/**
 * The manage page in a frame on the seller's own site: `manage?manage_session=…&embed=true#appearance=…`. The app can add
 * - `&quantity=5`: the seats to open with
 * - `&step=cancel`: open at the question whether to cancel
 * - `&noun=subscription`: say "subscription" and not "membership"
 */
export default function EmbeddedManage() {
  const props = cast<
    | { expired: true }
    | { expired?: false; ended: "ended" | "paid_off"; is_installment_plan: boolean }
    | {
        expired?: false;
        ended?: undefined;
        subscription: Pick<Managed["subscription"], "alive" | "pending_cancellation">;
      }
  >(usePage().props);
  const appearance = useFrameAppearance(true);
  const url = new URL(useOriginalLocation());
  // The form took what only the first opening needs out of the address. The router has to know, or it brings the old
  // address back as one more step in the history of the page around the frame.
  useRunOnce(() => router.replace({ url: window.location.href, preserveScroll: true, preserveState: true }));
  const [changed, setChanged] = React.useState<{ times: number; done: string | null }>({ times: 0, done: null });
  const closed = props.expired ? "expired" : props.ended ? "ended" : null;
  React.useEffect(() => {
    if (closed) tellParentOfMembership(closed);
  }, [closed]);
  const noun = url.searchParams.get("noun") === "subscription" ? "subscription" : "membership";
  const ends = !props.expired && !props.ended && (props.subscription.pending_cancellation || !props.subscription.alive);
  useOnChange(() => {
    if (ends) tellParentOfMembership("cancelled");
  }, [ends]);
  // Each change starts a new form from the new plan. Only the first form starts from what the app asks for.
  const form = `${changed.times} ${ends}`;
  const [firstForm] = React.useState(form);
  const isFirstForm = form === firstForm;
  const asked = isFirstForm ? parseInt(url.searchParams.get("quantity") ?? "", 10) : 0;
  const startsWithCancel = isFirstForm && url.searchParams.get("step") === "cancel";

  return (
    <CheckoutThemeProvider value={{ theme: appearance?.theme ?? null, stripe_fonts_css_source: "", appearance }}>
      {appearance ? <style>{appearance.css}</style> : null}
      <EmbeddedCheckoutFrame>
        <div data-slot="checkout-page" className="@container mx-auto max-w-2xl p-4">
          {props.expired ? (
            <p className="py-2 text-center">This page has expired. Open it again to make changes.</p>
          ) : props.ended ? (
            <p className="py-2 text-center">
              {`This ${props.is_installment_plan ? "installment plan" : noun} ${props.ended === "paid_off" ? "is paid off" : "has ended"}.`}
            </p>
          ) : (
            <ManageForm
              key={form}
              quantity={asked > 0 ? asked : null}
              noun={noun}
              startsWithCancel={startsWithCancel}
              // What was saved before says nothing about a membership that ends.
              done={ends ? null : changed.done}
              onDone={(done) => {
                tellParentOfMembership("updated");
                router.reload({ onFinish: () => setChanged(({ times }) => ({ times: times + 1, done })) });
              }}
              onOfferTaken={(done) => {
                tellParentOfMembership("updated");
                setChanged(({ times }) => ({ times: times + 1, done }));
              }}
            />
          )}
        </div>
      </EmbeddedCheckoutFrame>
    </CheckoutThemeProvider>
  );
}
EmbeddedManage.loggedInUserLayout = true;
