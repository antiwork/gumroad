import { router, useForm, usePage } from "@inertiajs/react";
import { parseISO } from "date-fns";
import * as React from "react";

import { confirmLineItem } from "$app/data/purchase";
import { updateSubscription } from "$app/data/subscription";
import {
  type CancellationOffer,
  describeCancellationOffer,
  describeScheduledChange,
  type ScheduledChange,
} from "$app/pages/Subscriptions/plans";
import {
  applyPlanChangeSelection,
  initialSubscriptionUnitPrice,
  selectedSubscriptionTotal,
  planChangeDiscount,
  subscriptionPriceIncludesDiscount,
  subscriptionPWYWMinimumUnitPrice,
  unitPriceForSubscriptionTotal,
  withOncePerCartMinimum,
} from "$app/pages/Subscriptions/price";
import { SavedCreditCard } from "$app/parsers/card";
import { Discount } from "$app/parsers/checkout";
import { CustomFieldDescriptor, ProductNativeType } from "$app/parsers/product";
import { cast } from "$app/utils/cast";
import {
  CurrencyCode,
  formatPriceCentsWithCurrencySymbol,
  formatUSDCentsWithExpandedCurrencySymbol,
  getMinPriceCents,
} from "$app/utils/currency";
import {
  formatRecurrence,
  recurrenceLabels,
  recurrenceNames,
  numberOfMonthsInRecurrence,
  RecurrenceId,
} from "$app/utils/recurringPricing";

import { Button } from "$app/components/Button";
import { Creator } from "$app/components/Checkout/cartState";
import {
  createReducer,
  StateContext,
  Product as PaymentProduct,
  SubscriptionPlanSelection,
  getTotalPrice,
} from "$app/components/Checkout/payment";
import { PaymentForm } from "$app/components/Checkout/PaymentForm";
import { Modal } from "$app/components/Modal";
import {
  Option,
  PriceSelection,
  ConfigurationSelector,
  Product as ConfigurationSelectorProduct,
} from "$app/components/Product/ConfigurationSelector";
import { showAlert } from "$app/components/server-components/Alert";
import { Alert } from "$app/components/ui/Alert";
import { Card, CardContent } from "$app/components/ui/Card";
import { useOnChangeSync } from "$app/components/useOnChange";
import { useOriginalLocation } from "$app/components/useOriginalLocation";

type Props = {
  product: {
    id: string;
    permalink: string;
    name: string;
    native_type: ProductNativeType;
    require_shipping: boolean;
    custom_fields: CustomFieldDescriptor[];
    supports_paypal: "native" | "braintree" | null;
    paypal_card_funding_disabled: boolean;
    link_disabled: boolean;
    creator: Creator;
    currency_code: CurrencyCode;
    options: Option[];
    price_cents: number;
    is_tiered_membership: boolean;
    is_legacy_subscription: boolean;
    is_multiseat_license: boolean;
    recurrences: { id: string; recurrence: RecurrenceId; price_cents: number }[];
    pwyw: { suggested_price_cents: number | null } | null;
    installment_plan: { number_of_installments: number } | null;
    exchange_rate: number;
    shippable_country_codes: string[];
    ships_nowhere?: boolean;
  };
  subscription: {
    id: string;
    recurrence: RecurrenceId;
    option_id: string | null;
    price: number;
    next_charge_price?: number;
    keeps_trial_price: boolean;
    original_price: number;
    remaining_discount: { payments: number | null; regular_price: number } | null;
    pre_discount_price: number;
    quantity: number;
    alive: boolean;
    pending_cancellation: boolean;
    requires_new_payment_method: boolean;
    prorated_discount_price_cents: number;
    discount: Discount | null;
    option_discounts: Record<string, Discount | null>;
    end_time_of_subscription: string;
    successful_purchases_count: number;
    remaining_charges_count: number | null;
    is_single_charge: boolean;
    is_in_free_trial: boolean;
    is_test: boolean;
    is_overdue_for_charge: boolean;
    payment_method_update_required: boolean;
    payment_method_confirmation_pending: boolean;
    is_gift: boolean;
    is_installment_plan: boolean;
    current_recurrence_available: boolean;
    cancellation_offer: CancellationOffer | null;
  };
  contact_info: {
    email: string;
    full_name: string;
    street: string;
    city: string;
    state: string;
    zip: string;
    country: string;
  };
  countries: Record<string, string>;
  us_states: string[];
  ca_provinces: string[];
  used_card: SavedCreditCard | null;
  // `usable` is false when the seller can no longer charge this account for the subscription.
  used_paypal: { visual: string; usable: boolean } | null;
  recaptcha_key: string | null;
  recaptcha_before_card_setup: boolean;
  card_setup_recaptcha_score_key: string | null;
  paypal_client_id: string;
  request_apple_pay_merchant_tokens: boolean;
  // Set when the page was opened from the seller's own site. Each request proves itself with it.
  manage_session: string | null;
  scheduled_change: ScheduledChange | null;
};

const isSamePlan = (one: PriceSelection, other: PriceSelection) =>
  one.optionId === other.optionId && one.recurrence === other.recurrence && one.quantity === other.quantity;

const getRequestedChange = (
  params: URLSearchParams,
  recurrences: Props["product"]["recurrences"],
): ScheduledChange | null => {
  const recurrence = recurrences.find(({ recurrence }) => recurrence === params.get("recurrence"))?.recurrence;
  const quantity = parseInt(params.get("quantity") ?? "", 10);
  const price = parseInt(params.get("price") ?? "", 10);
  if (!recurrence || !(quantity > 0) || !(price >= 0)) return null;
  return { option_id: params.get("option"), name: null, recurrence, quantity, price };
};

/** What the buyer's choice costs and when, and the requests that make it so: the same for this page and the one in a frame. */
export const useManagedSubscription = ({
  frame,
  onDone,
  onOfferTaken,
  onAsked,
  onError,
}: {
  // What the seller's app asks for: the seats to open with, and its own word for a membership.
  frame?: { quantity: number | null; noun: string };
  onDone: (message: string, next: string | null) => void;
  // The member stays for the seller's lower price. The page has the new plan already.
  onOfferTaken: (message: string) => void;
  // The member has an email from Gumroad to agree to the higher price. Nothing changed yet.
  onAsked: (message: string) => void;
  // With `cardRefused`, the card field says the message too.
  onError: (message: string, options?: { html?: boolean; expired?: boolean; cardRefused?: boolean }) => void;
}) => {
  const {
    product,
    subscription,
    recaptcha_key,
    recaptcha_before_card_setup,
    card_setup_recaptcha_score_key,
    paypal_client_id,
    contact_info,
    countries,
    us_states,
    ca_provinces,
    used_card,
    used_paypal,
    request_apple_pay_merchant_tokens,
    manage_session,
    scheduled_change,
  } = cast<Props>(usePage().props);

  const url = new URL(useOriginalLocation());

  const subscriptionEntity = subscription.is_installment_plan ? "installment plan" : (frame?.noun ?? "membership");
  const restartable = !subscription.alive || subscription.pending_cancellation;
  const isResubscribing =
    !subscription.alive && !subscription.pending_cancellation && !subscription.is_installment_plan;
  const pricingDiscount = subscription.is_installment_plan ? null : subscription.discount;
  const optionDiscounts = subscription.is_installment_plan ? {} : subscription.option_discounts;
  // The checkout around a frame says "US$8". The product page behind this page says "$8".
  const formatPlanPrice = (cents: number) =>
    frame && product.currency_code === "usd"
      ? formatUSDCentsWithExpandedCurrencySymbol(cents)
      : formatPriceCentsWithCurrencySymbol(product.currency_code, cents, { symbolFormat: "long" });

  // A restart or an overdue payment makes a change at once, so in a tab the buyer starts from the plan they had.
  const scheduledChange = !frame && (isResubscribing || subscription.is_overdue_for_charge) ? null : scheduled_change;
  // The seller may have taken away the tier, the billing period or the seats since the buyer chose them.
  const isOffered = (plan: ScheduledChange) =>
    [subscription.option_id, ...product.options.map(({ id }) => id)].includes(plan.option_id) &&
    product.recurrences.some(({ recurrence }) => recurrence === plan.recurrence) &&
    (product.is_multiseat_license || plan.quantity === subscription.quantity);
  const offeredChange = scheduledChange && isOffered(scheduledChange) ? scheduledChange : null;
  // The change to confirm, from the link in the email that asks the member. The checkout state takes it out of the
  // address when the page opens, so the page does not choose it again after a save.
  const requestedChange = manage_session === null ? getRequestedChange(url.searchParams, product.recurrences) : null;

  const currentSelection: PriceSelection = {
    recurrence: subscription.recurrence,
    rent: false,
    optionId: subscription.option_id,
    quantity: subscription.quantity,
    price: {
      value: initialSubscriptionUnitPrice(subscription),
      error: false,
    },
    callStartTime: null,
    payInInstallments: subscription.is_installment_plan,
  };
  const toSelection = (plan: ScheduledChange): PriceSelection => {
    const buyerNamesPrice = product.is_tiered_membership
      ? product.options.find(({ id }) => id === plan.option_id)?.is_pwyw
      : !!product.pwyw;
    return {
      ...currentSelection,
      recurrence: plan.recurrence,
      optionId: plan.option_id,
      quantity: plan.quantity,
      ...(buyerNamesPrice && {
        price: { value: unitPriceForSubscriptionTotal(plan.price, plan.quantity, pricingDiscount), error: false },
      }),
    };
  };
  const scheduledSelection = offeredChange && toSelection(offeredChange);
  const requestedSelection = requestedChange && isOffered(requestedChange) ? toSelection(requestedChange) : null;
  // The plan that waits, and the one the buyer has, bring their own price unless the buyer typed another.
  const knownPlans = scheduledSelection ? [scheduledSelection, currentSelection] : [currentSelection];
  const withKnownPrice = (next: PriceSelection, previous: PriceSelection) => {
    const plan = knownPlans.find((known) => isSamePlan(known, next));
    // Another tier or billing period empties the price. Another number of seats keeps it.
    const isTyped = next.price.value !== null && !knownPlans.some(({ price }) => price.value === next.price.value);
    return plan && !isTyped && !isSamePlan(plan, previous) ? { ...next, price: plan.price } : next;
  };
  const [selection, setAnySelection] = React.useState<PriceSelection>(() => {
    const first = requestedSelection ?? scheduledSelection ?? currentSelection;
    return product.is_multiseat_license && frame?.quantity
      ? withKnownPrice({ ...first, quantity: frame.quantity }, first)
      : first;
  });
  const setSelection: React.Dispatch<React.SetStateAction<PriceSelection>> = (action) =>
    setAnySelection((previous) => withKnownPrice(typeof action === "function" ? action(previous) : action, previous));
  const currentOption = product.options.find(({ id }) => id === subscription.option_id);
  const currentSubscriptionUnitPrice = initialSubscriptionUnitPrice(subscription);
  const hasPriceChanged =
    currentOption != null &&
    Math.round(currentSubscriptionUnitPrice) !==
      currentOption.recurrence_price_values?.[subscription.recurrence]?.price_cents;
  // A tiered discount can make today's price free while the next charge is not, so don't promise it will remain.
  const nextChargePrice = subscription.next_charge_price ?? 0;
  let currentPriceNote = " This price will remain the same when updating your payment method.";
  if (scheduledChange) currentPriceNote = "";
  else if (nextChargePrice > subscription.price)
    currentPriceNote = ` Your next charge will be ${formatPlanPrice(nextChargePrice)}.`;
  const period = formatRecurrence(subscription.recurrence, subscription.is_single_charge);
  const endingDiscount = subscription.remaining_discount?.payments ? subscription.remaining_discount : null;
  let currentPlanStatus: string | undefined;
  if (endingDiscount && subscription.price > 0 && !restartable && !scheduledChange)
    currentPlanStatus = `You pay ${formatPlanPrice(subscription.price)} ${period} for ${endingDiscount.payments === 1 ? "1 more payment" : `${endingDiscount.payments} more payments`}. After that, it's ${formatPlanPrice(endingDiscount.regular_price)} ${period}.`;
  else if (hasPriceChanged && !isResubscribing)
    currentPlanStatus = `Your current plan is ${formatPlanPrice(Math.round(currentSubscriptionUnitPrice))} ${period}, ${pricingDiscount && subscriptionPriceIncludesDiscount(pricingDiscount) ? "with your discount" : "based on previous pricing"}.${currentPriceNote}`;
  const configurationSelectorProduct: ConfigurationSelectorProduct = {
    ...product,
    is_single_charge: subscription.is_single_charge,
    options: product.options.map((option) =>
      option.id === subscription.option_id ? { ...option, status: currentPlanStatus } : option,
    ),
    recurrences: { default: subscription.recurrence, enabled: product.recurrences },
    is_tiered_membership: product.is_tiered_membership,
    is_legacy_subscription: product.is_legacy_subscription,
    rental: null,
    is_quantity_enabled: false,
    quantity_remaining: null,
    is_multiseat_license: product.is_multiseat_license,
    ppp_details: null,
  };

  const keepsTrialPrice = isResubscribing && subscription.keeps_trial_price && !subscription.is_overdue_for_charge;
  const optionDiscountsFor = ({ recurrence, quantity }: PriceSelection) =>
    keepsTrialPrice && currentOption && recurrence === subscription.recurrence && quantity === subscription.quantity
      ? { ...optionDiscounts, [currentOption.id]: null }
      : optionDiscounts;

  const { isPWYW, priceCents, discountedPriceCents, discountedTotalCents } = applyPlanChangeSelection(
    configurationSelectorProduct,
    optionDiscountsFor(selection),
    pricingDiscount,
    selection,
  );
  const isQuantityChanged = selection.quantity !== subscription.quantity;
  const isRecurrenceChanged = selection.recurrence !== subscription.recurrence;
  const samePlan = isSamePlan(selection, currentSelection);
  const noChangesToNonPriceOptions = samePlan && !isResubscribing;

  const selectedTotalPrice =
    selection.price.value === null
      ? discountedTotalCents
      : selectedSubscriptionTotal({
          unitPrice: selection.price.value,
          quantity: selection.quantity,
          discount: pricingDiscount,
          minimumPrice: getMinPriceCents(product.currency_code),
        });
  // An overdue payment makes the change at once, so nothing waits any more.
  const isScheduledPlan =
    scheduledChange !== null &&
    !subscription.is_overdue_for_charge &&
    selection.optionId === scheduledChange.option_id &&
    selection.recurrence === scheduledChange.recurrence &&
    selection.quantity === scheduledChange.quantity &&
    (!isPWYW || selectedTotalPrice === scheduledChange.price);
  const price = isScheduledPlan
    ? scheduledChange.price
    : keepsTrialPrice && samePlan
      ? subscription.price
      : withOncePerCartMinimum(
          isPWYW || noChangesToNonPriceOptions ? selectedTotalPrice : discountedTotalCents,
          pricingDiscount,
          getMinPriceCents(product.currency_code),
        );
  const previousPrice = isResubscribing ? subscription.original_price : subscription.price;
  const samePlanAndPrice = samePlan && (!isPWYW || price === previousPrice);
  // The button of the page in a tab does not say that it takes the change back, so there the buyer must have chosen it.
  const takesBackChange =
    samePlanAndPrice &&
    (frame || requestedChange ? scheduledChange !== null : offeredChange !== null && !isScheduledPlan);
  const noChangesToCurrentPlan = samePlanAndPrice && !isResubscribing;
  // A tiered discount can be free now and paid at renewal; the card must be addable before then.
  const coveredRestart = isResubscribing && samePlanAndPrice && !subscription.is_overdue_for_charge;
  const renewalPrice = coveredRestart
    ? (subscription.next_charge_price ?? subscription.price)
    : noChangesToCurrentPlan
      ? Math.max(price, subscription.next_charge_price ?? 0)
      : price;
  const remainingDiscount = isResubscribing && samePlanAndPrice ? subscription.remaining_discount : null;
  const requirePayment =
    subscription.requires_new_payment_method || renewalPrice > 0 || (remainingDiscount?.regular_price ?? 0) > 0;
  // Billing compares the new total with the original purchase, even if a discount has since expired.
  const downgrade = isScheduledPlan || (!samePlanAndPrice && price < subscription.original_price);
  const deferredToRenewal =
    price > 0 && !subscription.is_in_free_trial && !subscription.is_overdue_for_charge && downgrade;
  const amountDueToday =
    subscription.is_overdue_for_charge || price === 0
      ? price
      : subscription.is_in_free_trial || samePlanAndPrice || downgrade
        ? 0
        : Math.max(price - subscription.prorated_discount_price_cents, getMinPriceCents(product.currency_code));

  // The seller's app opened this page, so the member agrees to a higher price in an email first. The server decides.
  // It also knows when a discount gets smaller over the years, which this page does not.
  const nextTerms = scheduled_change ?? subscription;
  // While a discount lasts, a dearer plan can cost the same or less. So what a payment costs after it counts, too.
  const regularPrice = !endingDiscount
    ? price
    : samePlanAndPrice
      ? endingDiscount.regular_price
      : priceCents * selection.quantity;
  const nextRegularPrice = !endingDiscount
    ? nextTerms.price
    : scheduled_change
      ? applyPlanChangeSelection(configurationSelectorProduct, {}, null, toSelection(scheduled_change)).priceCents *
        scheduled_change.quantity
      : endingDiscount.regular_price;
  const months = numberOfMonthsInRecurrence(selection.recurrence ?? subscription.recurrence);
  const nextMonths = numberOfMonthsInRecurrence(nextTerms.recurrence);
  const isHigher = [
    { chosen: price, next: nextTerms.price },
    { chosen: regularPrice, next: nextRegularPrice },
  ].some(({ chosen, next }) => chosen > next || chosen / months > next / nextMonths);
  const asksMember =
    manage_session !== null &&
    (restartable ||
      (amountDueToday > 0 && !(subscription.is_overdue_for_charge && (samePlanAndPrice || downgrade))) ||
      (!isScheduledPlan &&
        (!samePlanAndPrice || takesBackChange || (subscription.is_overdue_for_charge && scheduled_change !== null)) &&
        isHigher));
  const confirmsRequest =
    requestedSelection !== null &&
    isSamePlan(selection, requestedSelection) &&
    !isScheduledPlan &&
    (restartable || !samePlanAndPrice || takesBackChange);

  let warning = null;
  if (
    !isScheduledPlan &&
    selection.optionId === subscription.option_id &&
    (hasPriceChanged || isRecurrenceChanged) &&
    !(keepsTrialPrice && samePlan)
  ) {
    const price = `${formatPlanPrice(discountedPriceCents)} ${formatRecurrence(selection.recurrence ?? subscription.recurrence, subscription.is_single_charge)}`;
    // A retired recurrence is only in the dropdown because it is currently this buyer's. Once the
    // plan change applies at renewal it stops being re-added, so they cannot switch back.
    const irreversible = isRecurrenceChanged && !subscription.current_recurrence_available;
    const oneWayNote = irreversible
      ? ` Your current ${recurrenceLabels[subscription.recurrence]} billing is no longer offered on this ${subscriptionEntity}, so as long as the seller does not offer it again you will not be able to switch back.`
      : "";
    const deferralNote = deferredToRenewal ? ", starting at your next renewal" : "";
    if (isQuantityChanged && isRecurrenceChanged) {
      warning = `Changing the number of seats and adjusting the billing frequency will update your subscription to the current price of ${price} per seat${deferralNote}.${oneWayNote}`;
    } else if (isQuantityChanged) {
      warning = `Changing the number of seats will update your subscription to the current price of ${price} per seat${deferralNote}.`;
    } else if (isRecurrenceChanged) {
      warning = `Changing the billing frequency will update your subscription to the current price of ${price} per seat${deferralNote}.${oneWayNote}`;
    } else if (isResubscribing && (!coveredRestart || subscription.is_in_free_trial)) {
      warning = `Restarting will update your subscription to the current price of ${price} per seat.`;
    }
  }

  // Facts about the FUTURE payments of this subscription, declared as a recurring agreement on
  // the Apple Pay sheet (when the seller is in the merchant-token rollout) so Apple issues a
  // device-independent merchant token. `price` here is the currently selected plan's per-period
  // price — for installment plans, the server already reports the next payment's amount — which
  // is what future payments will charge, independent of amountDueToday (usually $0 for a plain
  // payment-method update).
  //
  // Lapsed subscriptions are deliberately INCLUDED: the pay button there is "Restart", which
  // resumes recurring billing — and a buyer restarting after renewal declines is the very case
  // where the old device-bound token died and a durable replacement matters most.
  //
  // `remainingCharges` bounds the agreement for fixed-length subscriptions: an installment plan
  // 1 payment into 3 has 2 payments left, and a fixed-duration membership similarly only bills
  // its remaining cycles. null means the subscription renews until cancelled; 0 (a fixed-length
  // subscription with every charge already collected) means nothing bills again, so no
  // agreement is declared.
  const remainingCharges = subscription.remaining_charges_count;
  const declareRecurring = remainingCharges === null || remainingCharges > 0;
  const renewalPriceCents = declareRecurring
    ? Math.round((remainingDiscount?.regular_price ?? renewalPrice) / product.exchange_rate)
    : null;
  const recurrence = selection.recurrence ?? subscription.recurrence;
  const subscriptionPlan: SubscriptionPlanSelection = {
    variants: selection.optionId ? [selection.optionId] : [],
    price_id: product.recurrences.find((recurrence) => recurrence.recurrence === selection.recurrence)?.id,
    quantity: selection.quantity,
    price_range: isPWYW ? (selection.price.value ?? 0) * selection.quantity : undefined,
    perceived_price_cents: price,
  };
  // Sent with a new card when the choice waits already, so that the seller does not hear of it twice.
  const currentPlan: SubscriptionPlanSelection = {
    variants: subscription.option_id ? [subscription.option_id] : [],
    price_id: product.recurrences.find(({ recurrence }) => recurrence === subscription.recurrence)?.id,
    quantity: subscription.quantity,
    price_range: currentOption?.is_pwyw ? subscription.price : undefined,
    perceived_price_cents: subscription.price,
  };
  const paymentProduct: PaymentProduct = {
    permalink: product.permalink,
    name: product.name,
    creator: product.creator,
    quantity: 1,
    price: Math.round(amountDueToday / product.exchange_rate),
    renewalPriceCents,
    payInInstallments: subscription.is_installment_plan,
    installmentPlan:
      subscription.is_installment_plan && product.installment_plan && remainingCharges !== null && remainingCharges > 0
        ? {
            numberOfInstallments: product.installment_plan.number_of_installments,
            remainingInstallments: remainingCharges,
          }
        : null,
    durationInMonths:
      !subscription.is_installment_plan && remainingCharges !== null && remainingCharges > 0
        ? remainingCharges * numberOfMonthsInRecurrence(recurrence)
        : null,
    requireShipping: product.require_shipping,
    customFields: [], // Custom fields were already collected during original purchase
    bundleProductCustomFields: [],
    supportsPaypal: product.supports_paypal,
    paypalCardFundingDisabled: product.paypal_card_funding_disabled,
    testPurchase: subscription.is_test,
    requirePayment,
    subscription_id: subscription.id,
    manage_session,
    confirmedByEmail: asksMember,
    subscriptionPlan,
    recommended_by: null,
    shippableCountryCodes: product.shippable_country_codes,
    shipsNowhere: product.ships_nowhere ?? false,
    hasTippingEnabled: false,
    hasFreeTrial: false,
    isPreorder: false,
    nativeType: product.native_type,
    recurrence: declareRecurring && !subscription.is_installment_plan ? recurrence : null,
    canGift: false,
  };
  let payLabel = restartable ? `Restart ${subscriptionEntity}` : `Update ${subscriptionEntity}`;
  if (asksMember) payLabel = `Email me a link to ${restartable ? "restart" : "confirm"}`;
  const reducer = createReducer({
    country: contact_info.country,
    email: contact_info.email,
    fullName: contact_info.full_name,
    address: contact_info,
    countries,
    usStates: us_states,
    caProvinces: ca_provinces,
    tipOptions: [],
    defaultTipOption: 0,
    savedCreditCard: used_card,
    savedPayPal: used_paypal?.usable ? { visual: used_paypal.visual } : null,
    state: contact_info.state,
    products: [paymentProduct],
    payLabel,
    recaptchaKey: card_setup_recaptcha_score_key ?? recaptcha_key,
    recaptchaScoreBased: card_setup_recaptcha_score_key !== null,
    recaptchaChallengeKey: recaptcha_key,
    recaptchaScoreAtCardSetupOnly: true,
    recaptchaBeforeCardSetup: recaptcha_before_card_setup,
    paypalClientId: paypal_client_id,
    gift: null,
    // Always on since the require_email_typo_acknowledgment rollout flag was removed
    // (100% enabled in production since 2025-08; see gumroad-private#1208).
    requireEmailTypoAcknowledgment: true,
    // This page uses the CardElement integration (the createReducer default); only the Apple Pay
    // merchant-token rollout flag is threaded through, so a payment-method update via Apple Pay
    // declares the subscription's recurring agreement (see paymentProduct above).
    checkoutPayment: {
      integration: "card_element",
      fallback_reason: "not_checkout",
      disable_wallets: false,
      request_apple_pay_merchant_tokens,
      payment_element_wallets: false,
      flat_payment_methods: false,
      // This page builds its own card-element config, so the seller's Link opt-out has to come off
      // the product payload — the checkout page's own config never reaches here.
      stripe_link_enabled: !product.link_disabled,
      elements_options: null,
    },
  });
  const [state, dispatchAction] = reducer;
  React.useEffect(
    () => dispatchAction({ type: "update-products", products: [paymentProduct] }),
    // renewalPriceCents and recurrence feed the Apple Pay recurring declaration and can change
    // without changing amountDueToday (e.g. switching plans while today's charge stays $0).
    [
      amountDueToday,
      asksMember,
      requirePayment,
      renewalPriceCents,
      recurrence,
      selection.optionId,
      selection.quantity,
      selection.price.value,
      price,
    ],
  );
  React.useEffect(() => dispatchAction({ type: "set-value", warning }), [warning]);
  React.useEffect(() => dispatchAction({ type: "set-value", payLabel }), [payLabel]);
  const totalPrice = getTotalPrice(state);
  const vat =
    state.surcharges.type === "loaded"
      ? state.surcharges.result.tax_cents + state.surcharges.result.tax_included_cents
      : 0;
  // False when the price already has the tax inside it.
  const addsTaxToPrice = state.surcharges.type === "loaded" && state.surcharges.result.tax_cents > 0;

  async function pay() {
    if (state.status.type !== "finished") return;
    // The card in a wallet is not the one that the card fields show, so its refusal must not mark them.
    const usesCardFields = state.paymentMethod === "card";
    let cardRefusal: string | undefined;
    const result = await updateSubscription({
      cardParams:
        state.status.paymentMethod.type === "not-applicable" ||
        state.status.paymentMethod.type === "saved" ||
        // Client-confirm never occurs here: UPI registration is an acquisition-only checkout
        // lane, so subscription management only sees server-confirm methods.
        state.status.paymentMethod.type === "payment-element-client-confirm"
          ? null
          : state.status.paymentMethod.cardParamsResult.cardParams,
      recaptchaResponse: state.status.recaptchaResponse ?? null,
      recaptchaPass: state.status.recaptchaPass ?? null,
      declined: url.searchParams.get("declined") === "true",
      subscription_id: subscription.id,
      manage_session,
      ...(isScheduledPlan ? currentPlan : subscriptionPlan),
      ...(takesBackChange ? { keep_current_plan: true } : {}),
      perceived_upgrade_price_cents: amountDueToday,
      contact_info: {
        country: state.country,
        email: state.email,
        state: state.state,
        full_name: state.fullName,
        street_address: state.address,
        zip_code: state.zipCode,
        city: state.city,
      },
    });
    if (result.type === "recaptcha-required") {
      // Returns before the cancel below, which would drop the new CAPTCHA and leave the buyer on the form.
      dispatchAction({ type: "remint-recaptcha" });
      return;
    }
    if (result.type === "done") {
      onDone(result.message, result.next);
    } else if (result.type === "confirmation_sent") {
      onAsked(result.message);
    } else if (result.type === "requires_card_action") {
      await confirmLineItem({
        success: true,
        requires_card_action: true,
        client_secret: result.client_secret,
        purchase: result.purchase,
      }).then((itemResult) => {
        if (itemResult.success) {
          onDone(`Your ${subscriptionEntity} has been updated.`, null);
        } else {
          if (usesCardFields && itemResult.card_refused) cardRefusal = itemResult.error_message;
          onError(
            itemResult.error_message ??
              "We couldn't confirm your payment. Refresh this page to check your membership before you try again.",
            { cardRefused: cardRefusal !== undefined },
          );
        }
      });
    } else if (result.restartAtCheckoutUrl) {
      const escape = (s: string) => s.replace(/[&<>"']/gu, (c) => `&#${c.charCodeAt(0)};`);
      onError(
        `${escape(result.message)} <a href="${escape(result.restartAtCheckoutUrl)}">Subscribe from the product page</a>`,
        { html: true },
      );
    } else {
      if (usesCardFields && result.cardRefused) cardRefusal = result.message;
      onError(result.message, {
        html: true,
        expired: result.expired ?? false,
        cardRefused: cardRefusal !== undefined,
      });
    }
    dispatchAction({ type: "cancel", cardRefusal });
  }
  React.useEffect(() => void pay(), [state.status]);

  // show (the Stripe Payment Request method that triggers the Apple Pay
  // modal) can't be called in asynchronous code, so we have to use a
  // synchronous layout effect.
  useOnChangeSync(() => {
    if (state.status.type === "offering") dispatchAction({ type: "validate" });
  }, [state.status.type]);

  const cancelForm = useForm({ manage_session, ...(frame && { embed: true }) });
  const unsubscribe = () => {
    const address = window.location.href;
    cancelForm.post(Routes.unsubscribe_by_user_subscription_path(subscription.id), {
      preserveScroll: true,
      // The answer comes with a plain address. A frame goes back to its own, which has the seller's look and word, and
      // adds no step to the history of the page around it.
      ...(frame && {
        replace: true,
        onSuccess: () => router.replace({ url: address, preserveScroll: true, preserveState: true }),
      }),
      onError: () => showAlert("Sorry, something went wrong.", "error"),
    });
  };

  const formattedSubscriptionEndDate = parseISO(subscription.end_time_of_subscription).toLocaleDateString(undefined, {
    day: "numeric",
    month: "short",
    year: "numeric",
  });
  const isFutureEndDate = parseISO(subscription.end_time_of_subscription) > new Date();

  const offer =
    subscription.cancellation_offer &&
    describeCancellationOffer(subscription.cancellation_offer, {
      entity: subscriptionEntity,
      recurrence: subscription.recurrence,
      date: formattedSubscriptionEndDate,
      formatPrice: formatPlanPrice,
    });
  const offerForm = useForm({ manage_session, ...(frame && { embed: true }) });
  const acceptOffer = (onRefused?: () => void) => {
    const address = window.location.href;
    const { price, payments } = subscription.cancellation_offer ?? {};
    // An expired session has no subscription.
    const updated = ({ props }: { props: object }) => cast<{ subscription?: typeof subscription }>(props).subscription;
    offerForm.transform((data) => ({ ...data, price_cents: price, payments }));
    offerForm.post(Routes.accept_cancellation_offer_subscription_path(subscription.id), {
      preserveScroll: true,
      // In a tab the page starts again from the new plan. While there is an offer, the question stays open with it.
      preserveState: frame ? true : (page) => !!updated(page)?.cancellation_offer,
      ...(frame && { replace: true }),
      onSuccess: (page) => {
        if (frame) router.replace({ url: address, preserveScroll: true, preserveState: true });
        const now = updated(page);
        if (!offer || !now) return;
        // The layout has the server's message about a refusal in a tab only. A frame gets no cookies, so what the next
        // payment costs now is the one sign that both have.
        if (now.next_charge_price === price) onOfferTaken(offer.done);
        else onRefused?.();
      },
      onError: () => showAlert("We couldn't save this. Please try again.", "error"),
    });
  };

  const scheduledNotice =
    scheduledChange &&
    describeScheduledChange(scheduledChange, {
      current: { ...subscription, name: currentOption?.name ?? null },
      entity: subscriptionEntity,
      price: `${formatPlanPrice(scheduledChange.price)} ${recurrenceLabels[scheduledChange.recurrence]}`,
      date: formattedSubscriptionEndDate,
      onlyAfterRestart: subscription.pending_cancellation,
      offered: offeredChange !== null,
    });
  let discountNotice = "";
  if (declareRecurring && remainingDiscount) {
    const { payments, regular_price } = remainingDiscount;
    if (payments === null) {
      if (!subscription.is_overdue_for_charge) discountNotice += " Your next renewal is free.";
      discountNotice += ` If your discount changes, you may pay up to ${formatPlanPrice(regular_price)} ${recurrenceLabels[recurrence]}.`;
    } else if (subscription.is_overdue_for_charge) {
      discountNotice +=
        payments === 1
          ? " Your discount covers this billing period."
          : ` Your discount covers ${payments} billing periods, including this one.`;
    } else if (renewalPrice === 0) {
      discountNotice += payments === 1 ? " Your next renewal is free." : ` Your next ${payments} renewals are free.`;
    } else {
      discountNotice +=
        payments === 1
          ? " Your discount ends after that payment."
          : ` Your discount ends after ${payments} more payments.`;
    }
    if (payments !== null)
      discountNotice += ` After that, you pay ${formatPlanPrice(regular_price)} ${recurrenceLabels[recurrence]}.`;
  }

  return {
    product,
    subscription,
    used_card,
    used_paypal,
    subscriptionEntity,
    restartable,
    isResubscribing,
    configuration: {
      product: configurationSelectorProduct,
      selection,
      setSelection,
      discount: pricingDiscount,
      discountForSelection: (previewSelection: PriceSelection) =>
        planChangeDiscount(optionDiscountsFor(previewSelection), pricingDiscount, previewSelection),
      pwywAmountIsAfterDiscount: subscriptionPriceIncludesDiscount(pricingDiscount),
      pwywMinimumPriceCents: subscriptionPWYWMinimumUnitPrice(priceCents, discountedPriceCents, pricingDiscount),
    },
    price,
    regularPrice,
    amountDueToday,
    renewalPrice,
    recurrence,
    samePlanAndPrice,
    isScheduledPlan,
    scheduledChange,
    scheduledNotice,
    takesBackChange,
    asksMember,
    confirmsRequest,
    payLabel,
    deferredToRenewal,
    coveredRestart,
    declareRecurring,
    remainingCharges,
    warning,
    discountNotice,
    reducer,
    totalPrice,
    vat,
    addsTaxToPrice,
    formatPlanPrice,
    formattedSubscriptionEndDate,
    isFutureEndDate,
    unsubscribe,
    unsubscribing: cancelForm.processing,
    offer,
    acceptOffer,
    acceptingOffer: offerForm.processing,
  };
};

export default function SubscriptionsManage() {
  // router.reload always preserves component state, so the reducer would keep the payment method
  // the page opened with after an update replaced it. A same-URL visit remounts with fresh props.
  const reloadPage = () =>
    router.visit(window.location.href, { preserveScroll: true, headers: { "Cache-Control": "no-cache" } });
  const {
    product,
    subscription,
    used_card,
    used_paypal,
    subscriptionEntity,
    restartable,
    isResubscribing,
    configuration,
    renewalPrice,
    recurrence,
    coveredRestart,
    declareRecurring,
    scheduledNotice,
    takesBackChange,
    asksMember,
    confirmsRequest,
    payLabel,
    discountNotice,
    reducer,
    totalPrice,
    vat,
    formatPlanPrice,
    formattedSubscriptionEndDate,
    isFutureEndDate,
    unsubscribe,
    unsubscribing,
    offer,
    acceptOffer,
    acceptingOffer,
  } = useManagedSubscription({
    onAsked: (message) => showAlert(message, "success"),
    onOfferTaken: (message) => showAlert(message, "success"),
    onDone: (message, next) => {
      showAlert(message, "success");
      if (next != null) {
        router.get(next);
      } else {
        reloadPage();
      }
    },
    onError: (message, { html = false } = {}) => showAlert(message, "error", { html }),
  });
  const [state] = reducer;
  const [showsOffer, setShowsOffer] = React.useState(false);
  const cancelRef = React.useRef<HTMLButtonElement>(null);
  const busy = unsubscribing || acceptingOffer;

  const hasSavedPaymentMethod = used_card != null || !!used_paypal?.usable;
  const isPendingFirstGifteePayment = subscription.is_gift && subscription.successful_purchases_count === 1;
  let restartNotice = "You won't pay anything today.";
  if (declareRecurring && renewalPrice > 0) {
    const dueDate = coveredRestart && isFutureEndDate ? ` on ${formattedSubscriptionEndDate}` : "";
    restartNotice += ` Your next payment is ${formatPlanPrice(renewalPrice)}${dueDate}. We bill you ${recurrenceNames[recurrence].toLowerCase()}.`;
  }
  restartNotice += discountNotice;
  const paymentNotice =
    isPendingFirstGifteePayment && isFutureEndDate && subscription.alive
      ? `Your first charge will be on ${formattedSubscriptionEndDate}.`
      : null;

  return (
    <Card className="input-group mx-auto my-8 max-w-2xl">
      <CardContent asChild>
        <header>
          {`Manage ${subscriptionEntity}`}
          <h2 className="grow">{product.name}</h2>
        </header>
      </CardContent>

      {!hasSavedPaymentMethod && subscription.is_gift ? (
        <CardContent>
          <Alert variant="warning" className="grow">
            Your {subscriptionEntity} is paid up until {formattedSubscriptionEndDate}. Add your own payment method below
            to ensure that your {subscriptionEntity} renews.
          </Alert>
        </CardContent>
      ) : null}

      {used_paypal && !used_paypal.usable ? (
        <CardContent>
          <Alert variant="warning" className="grow">
            Your saved payment method is PayPal{used_paypal.visual ? ` (${used_paypal.visual})` : ""}. It can't be used
            for this {subscriptionEntity} anymore, so choose a new payment method below.
          </Alert>
        </CardContent>
      ) : null}

      {subscription.payment_method_confirmation_pending ? (
        <CardContent>
          <Alert variant="warning" className="grow">
            Your bank is still confirming your card for recurring payments. You keep access in the meantime, and
            automatic renewals resume once your bank confirms.
          </Alert>
        </CardContent>
      ) : subscription.payment_method_update_required ? (
        <CardContent>
          <Alert variant="warning" className="grow">
            Automatic renewals are paused. You keep access in the meantime; update your payment method below to resume.
          </Alert>
        </CardContent>
      ) : null}

      {confirmsRequest ? (
        <CardContent>
          <Alert role="status" variant="info" className="grow text-pretty">
            {`This isn't done yet. To confirm, press "${payLabel}".`}
          </Alert>
        </CardContent>
      ) : null}

      {scheduledNotice ? (
        <CardContent>
          <Alert role="status" variant="info" className="grow text-pretty">
            {scheduledNotice}
          </Alert>
        </CardContent>
      ) : null}

      {!subscription.is_installment_plan ? (
        <CardContent className="grid grid-cols-1 gap-4 empty:hidden">
          <ConfigurationSelector {...configuration} />
        </CardContent>
      ) : null}

      <StateContext.Provider value={reducer}>
        {asksMember ? (
          <CardContent>
            {totalPrice
              ? `You'll be charged ${formatUSDCentsWithExpandedCurrencySymbol(totalPrice)} if you confirm today.`
              : restartable
                ? `Your ${subscriptionEntity} restarts only if you confirm.`
                : takesBackChange
                  ? "You keep your current plan only if you confirm."
                  : "We make this change only if you confirm."}
          </CardContent>
        ) : totalPrice !== null && (totalPrice > 0 || isResubscribing) ? (
          <CardContent>
            {totalPrice === 0
              ? restartNotice
              : vat > 0
                ? `You'll be charged ${formatUSDCentsWithExpandedCurrencySymbol(totalPrice)} today, including ${formatUSDCentsWithExpandedCurrencySymbol(vat)} for VAT in ${state.countries[state.country] ?? ""}.`
                : `You'll be charged ${formatUSDCentsWithExpandedCurrencySymbol(totalPrice)} today.`}
          </CardContent>
        ) : null}
        <CardContent>
          <PaymentForm className="w-full" borderless notice={paymentNotice} showCustomFields={false} />
        </CardContent>
      </StateContext.Provider>

      {!restartable && !subscription.is_installment_plan ? (
        <CardContent>
          <Button
            ref={cancelRef}
            color="danger"
            outline
            onClick={offer ? () => setShowsOffer(true) : unsubscribe}
            disabled={unsubscribing}
            className="grow basis-0"
          >
            {`Cancel ${subscriptionEntity}`}
          </Button>
          {offer ? (
            <Modal
              open={showsOffer}
              allowClose={!busy}
              onClose={() => setShowsOffer(false)}
              // Modal has no Dialog.Trigger, so Radix would drop focus to the body on close.
              onCloseAutoFocus={(event) => {
                event.preventDefault();
                cancelRef.current?.focus();
              }}
              title={offer.title}
              footer={
                <>
                  <Button color="danger" outline disabled={busy} onClick={unsubscribe}>
                    {unsubscribing ? "Cancelling..." : `Cancel ${subscriptionEntity}`}
                  </Button>
                  <Button color="primary" disabled={busy} onClick={() => acceptOffer()}>
                    {acceptingOffer ? "Saving..." : offer.label}
                  </Button>
                </>
              }
            >
              <p>{offer.terms}</p>
              <p>{`If you cancel, you keep your ${subscriptionEntity} until ${formattedSubscriptionEndDate} and pay nothing more.`}</p>
            </Modal>
          ) : null}
        </CardContent>
      ) : null}
    </Card>
  );
}
