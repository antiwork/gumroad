import { Minus, Plus } from "@boxicons/react";
import { router, usePage } from "@inertiajs/react";
import { addMonths } from "date-fns";
import * as React from "react";
import { flushSync } from "react-dom";

import { type ScheduledChange, useManagedSubscription } from "$app/pages/Subscriptions/Manage";
import { cast } from "$app/utils/cast";
import { classNames } from "$app/utils/classNames";
import { formatUSDCentsWithExpandedCurrencySymbol } from "$app/utils/currency";
import {
  numberOfMonthsInRecurrence,
  type RecurrenceId,
  recurrenceLabels,
  recurrenceNames,
} from "$app/utils/recurringPricing";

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

type Managed = ReturnType<typeof useManagedSubscription>;
type Refusal = { message: string; html: boolean };

const seats = (count: number) => (count === 1 ? "1 seat" : `${count} seats`);
// "US$8" as in the checkout, where the plan's own price is "$8".
const formatPrice = ({ product, formatPlanPrice }: Managed, cents: number) =>
  product.currency_code === "usd" ? formatUSDCentsWithExpandedCurrencySymbol(cents) : formatPlanPrice(cents);
const formatDay = (date: Date) =>
  date.toLocaleDateString(undefined, { day: "numeric", month: "short", year: "numeric" });
const every = (recurrence: RecurrenceId) => recurrenceLabels[recurrence].replace(/^a /u, "every ");

const getMethod = (state: State) => {
  if (!requiresPayment(state)) return "none";
  if (state.paymentMethod === "paypal" && state.savedPayPal) return "paypal";
  return state.usingSavedCard ? "saved card" : "new card";
};

type Plan = Pick<ScheduledChange, "option_id" | "name" | "recurrence" | "quantity">;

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

/** What `plan` has and `other` has not: its name, the words after "You keep", and the choice in its own field. */
const getDifferences = (plan: Plan, other: Plan) =>
  [
    { differs: plan.option_id !== other.option_id, name: plan.name, kept: plan.name, choice: plan.name },
    {
      differs: plan.recurrence !== other.recurrence,
      name: recurrenceNames[plan.recurrence].toLowerCase(),
      kept: `paying ${every(plan.recurrence)}`,
      choice: recurrenceNames[plan.recurrence],
    },
    {
      differs: plan.quantity !== other.quantity,
      name: seats(plan.quantity),
      kept: seats(plan.quantity),
      choice: plan.quantity,
    },
  ].filter(({ differs, name }) => differs && name);

// Where the buyer names the price, a change can have no difference but the price.
const getOnlyDifference = (plan: Plan, other: Plan) => {
  const [difference, ...others] = getDifferences(plan, other);
  return others.length > 0 ? undefined : difference;
};

/** The words for the buyer's choice. The sums come from `useManagedSubscription`, and today's total from the server. */
const describeChange = (managed: Managed, scheduledChange: ScheduledChange | null, addsCard: boolean) => {
  const { subscription, subscriptionEntity, restartable, recurrence, amountDueToday, totalPrice } = managed;
  const { current, chosen } = getPlans(managed);
  const paid = totalPrice === null ? "" : formatUSDCentsWithExpandedCurrencySymbol(totalPrice);
  const takesBack = scheduledChange !== null && managed.samePlanAndPrice;
  const samePlan = managed.samePlanAndPrice || managed.isScheduledPlan;
  const change = getOnlyDifference(chosen, current);
  const kept = getOnlyDifference(current, takesBack ? scheduledChange : chosen)?.kept ?? "what you have";
  const changesSeats = chosen.quantity !== current.quantity;

  const nextPayment =
    amountDueToday > 0
      ? formatDay(addMonths(new Date(), numberOfMonthsInRecurrence(recurrence)))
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
  let note: string | null = null;
  if (managed.discountNotice) note = managed.discountNotice.trim();
  else if (amountDueToday > 0)
    note = `A new ${period ?? "billing period"} starts today.${
      managed.price - unused === amountDueToday && unused > 0
        ? ` ${formatPrice(managed, unused)} off for unused time.`
        : ""
    }`;
  else if (subscription.is_in_free_trial) note = "Your free trial ends then.";
  else if (restartable) note = "You pay this only if you restart.";
  else if (managed.deferredToRenewal) note = `You keep ${kept} until then.`;
  else if (chargesLeft !== null) note = `${chargesLeft || "No"} ${chargesLeft === 1 ? "payment" : "payments"} left.`;
  else if (managed.renewalPrice > 0) note = `Renews ${every(recurrence)} until you cancel.`;

  let label = `Change ${subscriptionEntity}`;
  let done = "Your new card is saved.";
  if (amountDueToday > 0) {
    label = `${restartable ? "Restart and pay" : "Pay"} ${paid}`.trim();
    done = `You paid ${paid}.${changesSeats ? ` You have ${seats(chosen.quantity)} now.` : ""}`;
  } else if (restartable) {
    label = `Restart ${change && changesSeats && !samePlan ? `with ${change.name}` : subscriptionEntity}`;
    done = samePlan ? `Your ${subscriptionEntity} renews again.` : "Restarted.";
  } else if (takesBack) {
    label = `Keep ${kept}`;
    done = `Saved. You keep ${kept}.`;
  } else if (!samePlan) {
    if (change) label = `Change to ${change.name}`;
    done = "Saved.";
  } else if (addsCard || subscription.is_installment_plan) label = "Save card";

  return {
    label,
    done,
    note,
    nextPayment,
    showsRenewal: chargesLeft !== 0 && managed.renewalPrice > 0,
    unchanged: samePlan && !takesBack && !restartable && !addsCard && amountDueToday === 0,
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
  scheduledChange,
  done,
  price,
}: {
  managed: Managed;
  scheduledChange: ScheduledChange | null;
  done: string | null;
  price: string | null | undefined;
}) => {
  const { product, subscription, subscriptionEntity, used_card, used_paypal, formattedSubscriptionEndDate } = managed;
  const kept = product.is_multiseat_license ? seats(subscription.quantity) : `your ${subscriptionEntity}`;

  let scheduled = "";
  if (scheduledChange) {
    const { current } = getPlans(managed);
    const names = getDifferences(scheduledChange, current).map(({ name }) => name);
    const next =
      names.join(", ") ||
      `${formatPrice(managed, scheduledChange.price)} ${recurrenceLabels[scheduledChange.recurrence]}`;
    const old = getOnlyDifference(current, scheduledChange);
    scheduled = `Your ${subscriptionEntity} changes to ${next} on ${formattedSubscriptionEndDate}.`;
    if (old) scheduled += ` To keep ${old.kept}, choose ${old.choice}.`;
  }
  let fact = scheduled;
  if (done) fact = `${done} ${scheduled}`.trim();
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

const Bill = ({ managed, words }: { managed: Managed; words: ReturnType<typeof describeChange> }) => {
  const { totalPrice, vat, renewalPrice, recurrence } = managed;
  const loading = totalPrice === null;

  return (
    <div role="status" aria-busy={loading} className="grid gap-1 leading-snug">
      <div className="flex items-baseline justify-between gap-4">
        <span>
          <span className="font-semibold">Today</span>
          {vat > 0 ? (
            <span className="text-sm text-muted">{` with ${formatUSDCentsWithExpandedCurrencySymbol(vat)} tax`}</span>
          ) : null}
        </span>
        {loading ? (
          <Skeleton className="h-3 w-16" />
        ) : (
          <span className="font-semibold">{formatUSDCentsWithExpandedCurrencySymbol(totalPrice)}</span>
        )}
      </div>
      {words.showsRenewal ? (
        <div className="flex items-baseline justify-between gap-4 text-sm text-muted">
          <span>{words.nextPayment ? `From ${words.nextPayment}` : "After that"}</span>
          {loading ? (
            <Skeleton className="h-3 w-26" />
          ) : (
            <span>{`${formatPrice(managed, renewalPrice)} ${recurrenceLabels[recurrence]}${vat > 0 ? " plus tax" : ""}`}</span>
          )}
        </div>
      ) : null}
      {/* Room for the longest note, so that the page keeps its height while the buyer steps through the numbers. */}
      <p className="min-h-[2lh] text-sm text-pretty text-muted @[25rem]:min-h-[1lh]">{loading ? null : words.note}</p>
    </div>
  );
};

const CancelStep = ({ managed, onKeep }: { managed: Managed; onKeep: () => void }) => {
  const { product, subscription, subscriptionEntity, unsubscribe, unsubscribing } = managed;
  const headingRef = React.useRef<HTMLHeadingElement>(null);
  React.useEffect(() => headingRef.current?.focus(), []);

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
      </div>
      <Button color="primary" disabled={unsubscribing} onClick={unsubscribe}>
        {unsubscribing ? "Cancelling..." : `Cancel ${subscriptionEntity}`}
      </Button>
      <Button disabled={unsubscribing} onClick={onKeep}>
        {`Keep ${subscriptionEntity}`}
      </Button>
    </>
  );
};

const ManageFields = ({
  managed,
  scheduledChange,
  words,
  done,
  error,
  finished,
  onError,
}: {
  managed: Managed;
  scheduledChange: ScheduledChange | null;
  words: ReturnType<typeof describeChange>;
  done: string | null;
  error: Refusal | null;
  finished: boolean;
  onError: (error: Refusal | null) => void;
}) => {
  const { product, subscription, subscriptionEntity, configuration } = managed;
  const { selection, setSelection } = configuration;
  const [state, dispatch] = useState();
  const formRef = React.useRef<HTMLDivElement>(null);
  const cancelRef = React.useRef<HTMLButtonElement>(null);
  const [cancelling, setCancelling] = React.useState(false);
  // The seller's app knows its buyer, so the contact fields come only with a new card or when one is missing.
  const [asksContact, setAsksContact] = React.useState(false);
  if (!asksContact && getErrors(state).size > 0) setAsksContact(true);

  const method = getMethod(state);
  useStartPayment();
  useFocusOnInvalidField(formRef);
  const { cardSetup, containers } = useSecurityCheck(method === "none", (message) => onError({ message, html: false }));
  useHoldsBackReady(managed.totalPrice === null && state.surcharges.type !== "error");

  const option = configuration.product.options.find(({ id }) => id === subscription.option_id);
  const planName = option?.name ?? (subscription.is_installment_plan ? "Installment plan" : "Membership");
  const seatPrice = managed.price / selection.quantity;
  const seatsLeft = getMaxQuantity(
    configuration.product,
    product.options.find(({ id }) => id === selection.optionId) ?? null,
  );
  const hasChoices =
    !subscription.is_installment_plan &&
    (product.options.length > 1 || product.recurrences.length > 1 || !!product.pwyw || !!option?.is_pwyw);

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
              <span className="font-semibold">{formatPrice(managed, subscription.price)}</span>
              <span className="text-sm text-muted">{recurrenceNames[subscription.recurrence]}</span>
            </div>
          </div>
        </Part>
        <Part hidden={cancelling}>
          <Notice
            managed={managed}
            scheduledChange={scheduledChange}
            done={done}
            // Where the buyer has a choice, the price that they still pay stands with their tier.
            price={managed.warning ?? (hasChoices ? null : option?.status)}
          />
          {hasChoices ? (
            <ConfigurationSelector
              {...configuration}
              product={{ ...configuration.product, is_multiseat_license: false }}
            />
          ) : null}
          {product.is_multiseat_license ? (
            <ManageRow
              title="Seats"
              detail={Number.isInteger(seatPrice) ? `${formatPrice(managed, seatPrice)} each` : null}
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
          <Bill managed={managed} words={words} />
          {error ? (
            <Alert variant="danger">
              {error.html ? <div dangerouslySetInnerHTML={{ __html: error.message }} /> : error.message}
            </Alert>
          ) : null}
          <Button
            color="primary"
            disabled={words.unchanged || finished || isSubmitDisabled(state)}
            onClick={() => {
              onError(null);
              dispatch({ type: "offer" });
            }}
          >
            {finished || isProcessing(state)
              ? "Processing..."
              : state.surcharges.type === "error"
                ? "Try again"
                : words.label}
          </Button>
          {managed.restartable || subscription.is_installment_plan ? null : (
            <Button ref={cancelRef} disabled={finished || isProcessing(state)} onClick={() => setCancelling(true)}>
              {`Cancel ${subscriptionEntity}`}
            </Button>
          )}
          {state.recaptchaKey === null ? null : <RecaptchaDisclosure className="text-center" />}
        </Part>
        {cancelling ? (
          <Part>
            <CancelStep
              managed={managed}
              onKeep={() => {
                flushSync(() => setCancelling(false));
                cancelRef.current?.focus();
              }}
            />
          </Part>
        ) : null}
      </Parts>
      {containers}
    </div>
  );
};

const ManageForm = ({
  scheduledChange,
  quantity,
  done,
  onDone,
}: {
  scheduledChange: ScheduledChange | null;
  quantity: number | null;
  done: string | null;
  onDone: (done: string) => void;
}) => {
  const [error, setError] = React.useState<Refusal | null>(null);
  const [finished, setFinished] = React.useState(false);
  const managed = useManagedSubscription({
    frame: { scheduledChange, quantity },
    onDone: () => {
      setFinished(true);
      onDone(words.done);
    },
    onError: (message, { html = false, expired = false } = {}) =>
      expired ? router.reload() : setError({ message, html }),
  });
  const words = describeChange(managed, scheduledChange, getMethod(managed.reducer[0]) === "new card");
  // What was refused is not what the buyer chooses now.
  React.useEffect(() => setError(null), [managed.configuration.selection]);

  return (
    <StateContext.Provider value={managed.reducer}>
      <ManageFields
        managed={managed}
        scheduledChange={scheduledChange}
        words={words}
        done={done}
        error={error}
        finished={finished}
        onError={setError}
      />
    </StateContext.Provider>
  );
};

/** The manage page in a frame on the seller's own site: `manage?manage_session=…&embed=true&quantity=5#appearance=…`. */
export default function EmbeddedManage() {
  const props = cast<
    | { expired: true }
    | {
        expired?: false;
        subscription: Pick<Managed["subscription"], "alive" | "pending_cancellation">;
        scheduled_change: ScheduledChange | null;
      }
  >(usePage().props);
  const appearance = useFrameAppearance(true);
  const url = new URL(useOriginalLocation());
  const [changed, setChanged] = React.useState<{ times: number; done: string | null }>({ times: 0, done: null });
  const expired = props.expired ?? false;
  React.useEffect(() => {
    if (expired) tellParentOfMembership("expired");
  }, [expired]);
  const ends = !props.expired && (props.subscription.pending_cancellation || !props.subscription.alive);
  useOnChange(() => {
    if (ends) tellParentOfMembership("cancelled");
  }, [ends]);
  // Each change starts a new form from the new plan. Only the first form starts from the number that the app asks for.
  const form = `${changed.times} ${ends}`;
  const [firstForm] = React.useState(form);
  const asked = form === firstForm ? parseInt(url.searchParams.get("quantity") ?? "", 10) : 0;

  return (
    <CheckoutThemeProvider value={{ theme: appearance?.theme ?? null, stripe_fonts_css_source: "", appearance }}>
      {appearance ? <style>{appearance.css}</style> : null}
      <EmbeddedCheckoutFrame>
        <div data-slot="checkout-page" className="@container mx-auto max-w-2xl p-4">
          {props.expired ? (
            <p className="py-2 text-center">This page has expired. Open it again to make changes.</p>
          ) : (
            <ManageForm
              key={form}
              scheduledChange={props.scheduled_change}
              quantity={asked > 0 ? asked : null}
              done={changed.done}
              onDone={(done) => {
                tellParentOfMembership("updated");
                router.reload({ onFinish: () => setChanged(({ times }) => ({ times: times + 1, done })) });
              }}
            />
          )}
        </div>
      </EmbeddedCheckoutFrame>
    </CheckoutThemeProvider>
  );
}
EmbeddedManage.loggedInUserLayout = true;
