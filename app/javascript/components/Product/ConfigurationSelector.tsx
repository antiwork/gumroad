import {
  addMinutes,
  compareAsc,
  differenceInMinutes,
  eachDayOfInterval,
  eachMinuteOfInterval,
  endOfDay,
  format,
  interval,
  isEqual,
  max,
  min,
  roundToNearestMinutes,
  startOfDay,
  subMinutes,
} from "date-fns";
import * as React from "react";

import { CallAvailability, getRemainingCallAvailabilities } from "$app/data/call_availabilities";
import { Discount } from "$app/parsers/checkout";
import { ProductNativeType } from "$app/parsers/product";
import type { BuyerLocalPricing } from "$app/utils/buyerLocalPricing";
import {
  BuyerLocalCurrencyContext,
  CurrencyCode,
  currencyCodeList,
  formatBuyerLocalOrSetPrice,
  formatPriceCentsWithoutCurrencySymbol,
  formatPriceCentsWithoutCurrencySymbolAndComma,
  getMinPriceCents,
} from "$app/utils/currency";
import { formatCallDate } from "$app/utils/date";
import { fetchWithOneRetry, lazyWithRetry } from "$app/utils/lazy_chunk";
import { applyOfferCodeToCents, discountAppliesToOption } from "$app/utils/offer-code";
import { formatInstallmentPaymentSchedule } from "$app/utils/price";
import {
  durationForSelection,
  formatDurationInMonths,
  isSingleChargeDuration,
  MembershipLengthChoice,
  recurrenceNames,
  formatRecurrence,
  recurrenceDurationLabels,
  RecurrenceId,
} from "$app/utils/recurringPricing";
import { scrollIntoView } from "$app/utils/scrollIntoView";

import { Breaklines } from "$app/components/Breaklines";
import { Button } from "$app/components/Button";
import { ManageRow } from "$app/components/Checkout/ManageRow";
import { FallbackOnError } from "$app/components/FallbackOnError";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { NumberInput } from "$app/components/NumberInput";
import { PriceInput } from "$app/components/PriceInput";
import { needsOptionChoice } from "$app/components/Product/purchaseReadiness";
import { TypeSafeOptionSelect } from "$app/components/TypeSafeOptionSelect";
import { Alert } from "$app/components/ui/Alert";
import { CalendarPlaceholder } from "$app/components/ui/CalendarPlaceholder";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { Pill } from "$app/components/ui/Pill";
import { Select } from "$app/components/ui/Select";
import { Tab, Tabs } from "$app/components/ui/Tabs";
import { useRunOnce } from "$app/components/useRunOnce";

// The words the seller sees in the product editor, so a picker's group name matches the version,
// variant or tier they built. A call's options are its durations.
const optionSetLabel = (product: Product) =>
  product.is_tiered_membership
    ? "Tier"
    : product.native_type === "physical"
      ? "Variant"
      : product.native_type === "call"
        ? "Duration"
        : "Version";

const PWYWInput = React.forwardRef<
  HTMLInputElement,
  {
    currencyCode: CurrencyCode;
    cents: number | null;
    onChange: (newCents: number | null) => void;
    onBlur: () => void;
    suggestedPriceCents: number | null;
    hasError: boolean;
    hideLabel?: boolean;
    buyerLocal?: { currencyCode: CurrencyCode; rate: number } | null;
  }
>(({ currencyCode, cents, onChange, suggestedPriceCents, hasError, onBlur, hideLabel, buyerLocal }, ref) => {
  const uid = React.useId();

  // The buyer enters and sees their local currency, but selection.price.value (`cents`) stays in
  // the seller's set currency — the amount actually charged — so we convert only at this boundary.
  const inputCurrency = buyerLocal?.currencyCode ?? currencyCode;
  const toInputCents = (setCents: number | null) =>
    buyerLocal && setCents != null ? Math.round(setCents * buyerLocal.rate) : setCents;
  const toSetCents = (inputCents: number | null) =>
    buyerLocal && inputCents != null ? Math.round(inputCents / buyerLocal.rate) : inputCents;

  // Track the entered value in the input currency so set<->local round-trip rounding doesn't make
  // the field jitter while typing; resync only when the set price changes from outside this input.
  const [inputCents, setInputCents] = React.useState<number | null>(() => toInputCents(cents));
  const lastEmittedSetCents = React.useRef<number | null>(cents);
  React.useEffect(() => {
    if (cents !== lastEmittedSetCents.current) {
      lastEmittedSetCents.current = cents;
      setInputCents(toInputCents(cents));
    }
  }, [cents]);

  const handleChange = (newInputCents: number | null) => {
    setInputCents(newInputCents);
    const setCents = toSetCents(newInputCents);
    lastEmittedSetCents.current = setCents;
    onChange(setCents);
  };

  // Don't wrap this lone input in a flex <fieldset>+<legend>: that hides it from VoiceOver,
  // and aria-label="Price" would override the visible name and collide with the price display.
  return (
    <div className="flex flex-col gap-2">
      {!hideLabel ? (
        <Label htmlFor={uid} className="text-base leading-snug font-bold">
          Name a fair price:
        </Label>
      ) : null}
      <Fieldset state={hasError ? "danger" : undefined} style={{ display: "block" }}>
        <PriceInput
          id={uid}
          currencyCode={inputCurrency}
          cents={inputCents}
          onChange={handleChange}
          placeholder={`${formatPriceCentsWithoutCurrencySymbol(inputCurrency, toInputCents(suggestedPriceCents) || 0)}+`}
          hasError={hasError}
          onBlur={() => {
            const minPriceCents = getMinPriceCents(currencyCode);
            if (cents && cents < minPriceCents) onChange(minPriceCents);
            onBlur();
          }}
          ref={ref}
          {...(hideLabel ? { ariaLabel: "Name a fair price" } : {})}
        />
      </Fieldset>
    </div>
  );
});
PWYWInput.displayName = "PWYWInput";

export type PriceSelection = {
  rent: boolean;
  optionId: string | null;
  price: { error: boolean; value: number | null };
  quantity: number;
  recurrence: RecurrenceId | null;
  callStartTime: string | null;
  payInInstallments: boolean;
  renewsAfterDuration?: boolean | undefined;
};

export type Option = {
  id: string;
  name: string;
  quantity_left: number | null;
  description: string;
  price_difference_cents: number | null;
  recurrence_price_values:
    | {
        [key in RecurrenceId]?: { price_cents: number; suggested_price_cents: number | null };
      }
    | null;
  is_pwyw: boolean;
  duration_in_minutes: number | null;
  requires_shipping?: boolean;
  printed_by_lulu?: boolean;
  // Only on a printed copy that ships to fewer countries than its product.
  shippable_country_codes?: string[];
  status?: string | undefined;
};

export type Rental = { price_cents: number; rent_only: boolean };

export type PurchasingPowerParityDetails = { country: string; factor: number; minimum_price: number };

export type Recurrences = {
  default: RecurrenceId;
  enabled: { recurrence: RecurrenceId; price_cents: number; id: string; renewal_reminder_days?: number[] }[];
  free_trial_reminder_days?: number | null;
};

export type Product = {
  id: string;
  permalink: string;
  rental: Rental | null;
  options: Option[];
  currency_code: CurrencyCode;
  price_cents: number;
  installment_plan: { number_of_installments: number } | null;
  is_tiered_membership: boolean;
  is_legacy_subscription: boolean;
  is_quantity_enabled: boolean;
  is_multiseat_license: boolean;
  quantity_remaining: number | null;
  recurrences: Recurrences | null;
  duration_in_months?: number | null;
  // Set on the manage page, where the subscription and not the product decides how often the buyer pays.
  is_single_charge?: boolean;
  // Set when the seller lets the buyer pick between ending after duration_in_months and renewing.
  membership_length_choice?: MembershipLengthChoice | null;
  // default_price_cents is the amount the box starts with; null leaves it empty. Rails decides it.
  pwyw: { suggested_price_cents: number | null; default_price_cents?: number | null } | null;
  ppp_details: PurchasingPowerParityDetails | null;
  native_type: ProductNativeType;
  hide_sold_out_variants?: boolean;
  buyer_currency?: string | null;
  buyer_local_currency_rate?: number | null;
  buyer_local_currency_subunit_to_unit?: number | null;
  buyer_local_pricing?: BuyerLocalPricing | null;
};

export const buyerLocalContextFor = (product: Product): BuyerLocalCurrencyContext => ({
  currencyCode: product.currency_code,
  buyerCurrency: product.buyer_currency,
  buyerLocalCurrencyRate: product.buyer_local_currency_rate,
  buyerLocalCurrencySubunitToUnit: product.buyer_local_currency_subunit_to_unit,
  buyerLocalPricing: product.buyer_local_pricing,
});

export const getMaxQuantity = (product: Product, option: Option | null) =>
  option?.quantity_left != null && product.quantity_remaining !== null
    ? Math.min(option.quantity_left, product.quantity_remaining)
    : (option?.quantity_left ?? product.quantity_remaining);

export const hasMetDiscountConditions = (discount: Discount | null, quantity: number) =>
  quantity >= (discount?.minimum_quantity ?? 0);

export const buyerLocalPriceCentsForSelection = (
  buyerLocalPriceCents: number | null | undefined,
  discount: Discount | null,
  quantity: number,
) =>
  discount?.type === "fixed" && discount.once_per_cart && hasMetDiscountConditions(discount, quantity) && quantity > 1
    ? null
    : buyerLocalPriceCents;

export const computeDiscountedPrice = (
  priceCents: number,
  discount: Discount | null,
  product: Product,
): { value: number; ppp: boolean } => {
  const discountedPrice = { value: discount ? applyOfferCodeToCents(discount, priceCents) : priceCents, ppp: false };
  if (product.ppp_details && priceCents !== 0) {
    const pppDiscountedPrice = Math.max(
      Math.round(product.ppp_details.factor * priceCents),
      product.ppp_details.minimum_price,
    );
    if (pppDiscountedPrice < discountedPrice.value) return { value: pppDiscountedPrice, ppp: true };
  }
  return discountedPrice;
};

const applyOncePerCartDiscountToTotal = (priceCents: number, discount: Discount, currencyCode: CurrencyCode) => {
  const discountedTotal = applyOfferCodeToCents(discount, priceCents);
  return discountedTotal > 0 ? Math.max(discountedTotal, getMinPriceCents(currencyCode)) : 0;
};

export const computeSelectionDiscountedPrice = (
  priceCents: number,
  discount: Discount | null,
  product: Product,
  quantity: number,
) => {
  if (discount?.type !== "fixed" || !discount.once_per_cart) {
    return computeDiscountedPrice(priceCents, discount, product);
  }

  const pppDiscountedPrice = computeDiscountedPrice(priceCents, null, product);
  const discountTotal = applyOncePerCartDiscountToTotal(priceCents * quantity, discount, product.currency_code);
  if (pppDiscountedPrice.ppp && pppDiscountedPrice.value * quantity < discountTotal) {
    return pppDiscountedPrice;
  }

  if (quantity === 1) return { value: discountTotal, ppp: false };

  // The product page quotes one unit, while this discount applies to the cart total.
  return { value: priceCents, ppp: false };
};

export const withConfiguredOncePerCartAmount = (discount: Discount): Discount =>
  discount.type === "fixed" && discount.once_per_cart
    ? { ...discount, cents: discount.once_per_cart_amount_cents ?? discount.cents }
    : discount;

export const applySelection = (
  product: Product,
  discount: Discount | null,
  selection: PriceSelection,
  {
    preserveOncePerCartAllocation = false,
    discountConditionsVerified = false,
  }: { preserveOncePerCartAllocation?: boolean; discountConditionsVerified?: boolean } = {},
) => {
  const basePriceCents = !product.is_legacy_subscription
    ? selection.rent && product.rental
      ? product.rental.price_cents
      : product.price_cents
    : (product.recurrences?.enabled.find(({ recurrence }) => recurrence === selection.recurrence)?.price_cents ?? 0);
  const selectedOption = product.options.find(({ id }) => id === selection.optionId) ?? null;
  const maxQuantity = getMaxQuantity(product, selectedOption);
  const priceCents = basePriceCents + (selectedOption ? computeOptionPrice(selectedOption, selection.recurrence) : 0);
  // An option the code is not scoped to keeps its normal price, before and after purchase.
  const optionDiscount = discount && discountAppliesToOption(discount, product, selection.optionId) ? discount : null;
  const applicableDiscount =
    optionDiscount &&
    (discountConditionsVerified ||
      (hasMetDiscountConditions(optionDiscount, Math.min(selection.quantity, maxQuantity ?? Infinity)) &&
        priceCents * Math.min(selection.quantity, maxQuantity ?? Infinity) >=
          (optionDiscount.minimum_amount_cents ?? 0)))
      ? preserveOncePerCartAllocation
        ? optionDiscount
        : withConfiguredOncePerCartAmount(optionDiscount)
      : null;
  const discountedPrice = computeSelectionDiscountedPrice(priceCents, applicableDiscount, product, selection.quantity);
  const discountedTotalCents =
    applicableDiscount?.type === "fixed" && applicableDiscount.once_per_cart && !discountedPrice.ppp
      ? applyOncePerCartDiscountToTotal(priceCents * selection.quantity, applicableDiscount, product.currency_code)
      : discountedPrice.value * selection.quantity;
  return {
    selectedOption,
    basePriceCents,
    priceCents,
    applicableDiscount,
    discountedPriceCents: discountedPrice.value,
    discountedTotalCents,
    pppDiscounted: discountedPrice.ppp,
    isPWYW: product.is_tiered_membership ? (selectedOption?.is_pwyw ?? false) : !!product.pwyw,
    maxQuantity,
    hasOptions: product.options.length > 0,
    hasRentOption: product.rental && !product.rental.rent_only,
    hasMultipleRecurrences: product.recurrences && product.recurrences.enabled.length > 1,
    hasConfigurableQuantity:
      product.is_multiseat_license || (product.is_quantity_enabled && (maxQuantity === null || maxQuantity > 1)),
  };
};

export const computeOptionPrice = (option: Option, selectedRecurrence: RecurrenceId | null) =>
  (selectedRecurrence !== null ? (option.recurrence_price_values?.[selectedRecurrence]?.price_cents ?? 0) : 0) +
  (option.price_difference_cents ?? 0);

/** Rows have the price at the end of the line, and a label in front of each field. */
export type ConfigurationLayout = "cards" | "rows";

export const OptionRadioButton = ({
  disabled,
  selected,
  onClick,
  priceCents,
  name,
  description,
  quantityLeft,
  currencyCode,
  isPWYW,
  status,
  discount,
  recurrence,
  isGift = false,
  product,
  quantity = 1,
  hidePrice,
  includeInOffer = true,
  layout = "cards",
  formatPrice,
}: {
  disabled?: boolean;
  selected: boolean;
  onClick?: () => void;
  priceCents: number | null;
  name: string;
  description: string;
  quantityLeft?: number | null;
  currencyCode: CurrencyCode;
  isPWYW: boolean;
  status?: string | undefined;
  discount: Discount | null;
  recurrence?: RecurrenceId | null;
  isGift?: boolean;
  product: Product;
  quantity?: number;
  hidePrice?: boolean | undefined;
  includeInOffer?: boolean;
  layout?: ConfigurationLayout | undefined;
  formatPrice?: ((cents: number) => string) | undefined;
}) => {
  priceCents ??= 0;
  const { value: discountedPriceCents } = computeSelectionDiscountedPrice(priceCents, discount, product, quantity);
  const buyerLocalContext = buyerLocalContextFor(product);
  formatPrice ??= (cents) => formatBuyerLocalOrSetPrice(cents, buyerLocalContext, { undiscountedCents: priceCents });
  // aria-label overrides the button's content for screen readers, so everything
  // rendered inside (price, stock, description) must be re-exposed via
  // aria-describedby or it is never announced.
  const uid = React.useId();
  const priceId = hidePrice ? undefined : `${uid}-price`;
  const quantityLeftId = quantityLeft != null ? `${uid}-quantity-left` : undefined;
  const descriptionId = description ? `${uid}-description` : undefined;
  const statusId = status ? `${uid}-status` : undefined;
  const describedBy = [priceId, quantityLeftId, descriptionId, statusId].filter(Boolean).join(" ") || undefined;
  const price = (
    <>
      {discountedPriceCents < priceCents ? (
        <>
          <s>{formatPrice(priceCents)}</s>{" "}
        </>
      ) : null}
      {formatPrice(discountedPriceCents)}
      {isPWYW ? "+" : null}
    </>
  );
  const singleCharge =
    product.is_single_charge ??
    (recurrence ? isSingleChargeDuration(recurrence, product.duration_in_months ?? null) : false);
  const period = recurrence
    ? isGift
      ? ` for ${recurrenceDurationLabels[recurrence]}`
      : ` ${formatRecurrence(recurrence, singleCharge)}`
    : null;
  const offerPrice = includeInOffer ? (
    <>
      <div itemProp="price" className="hidden">
        {formatPriceCentsWithoutCurrencySymbolAndComma(currencyCode, discountedPriceCents)}
      </div>
      <div itemProp="priceCurrency" className="hidden">
        {currencyCode}
      </div>
    </>
  ) : null;
  return (
    <Tab
      isSelected={selected}
      asChild
      className={layout === "rows" ? undefined : recurrence ? "flex-col" : "max-sm:flex-wrap"}
    >
      <Button
        role="radio"
        aria-checked={selected}
        disabled={disabled}
        aria-label={name}
        aria-describedby={describedBy}
        onClick={onClick}
        {...(includeInOffer ? { itemProp: "offer", itemType: "https://schema.org/Offer", itemScope: true } : {})}
        className="items-start justify-start text-left"
      >
        {layout === "rows" ? (
          <div className="grid w-full gap-1 text-sm leading-snug font-normal">
            {/* A price that leaves the name less than half of the line goes below it. */}
            <div className="flex flex-wrap items-baseline gap-x-4 text-base">
              <h4 className="min-w-0 grow basis-1/2 text-base leading-snug font-semibold wrap-anywhere">{name}</h4>
              {hidePrice ? null : (
                <div id={priceId}>
                  <span className="align-baseline font-semibold [&>s]:font-normal [&>s]:text-muted">{price}</span>
                  <span className="align-baseline text-sm text-muted">{period}</span>
                  {offerPrice}
                </div>
              )}
            </div>
            {quantityLeft != null ? <div id={quantityLeftId}>{`${quantityLeft} left`}</div> : null}
            {description ? (
              <div id={descriptionId} className="text-muted">
                <Breaklines text={description} />
              </div>
            ) : null}
            {status ? <div id={statusId}>{status}</div> : null}
          </div>
        ) : (
          <>
            {status ? (
              <Alert id={statusId} role="status" variant="info">
                {status}
              </Alert>
            ) : null}
            {hidePrice ? null : (
              <Pill id={priceId} className="shrink-0 gap-1">
                {price}
                {period}
                {offerPrice}
              </Pill>
            )}
            {/* On phones the price keeps its line to itself when it would leave the name less than half of the row. */}
            <div className="max-sm:grow max-sm:basis-1/2">
              <h4>{name}</h4>
              {quantityLeft != null ? (
                <small id={quantityLeftId} className="block">{`${quantityLeft} left`}</small>
              ) : null}
              {description ? (
                <div id={descriptionId}>
                  <Breaklines text={description} />
                </div>
              ) : null}
            </div>
          </>
        )}
      </Button>
    </Tab>
  );
};

const getClientTimeZone = () => ({
  shortFormattedName: new Intl.DateTimeFormat("en-US", { timeZoneName: "short" }).format(new Date()).split(", ")[1],
  longFormattedName: new Intl.DateTimeFormat("en-US", { timeZoneName: "long" }).format(new Date()).split(", ")[1],
});

const roundToNearestDisplayTime = (time: Date) =>
  roundToNearestMinutes(time, { nearestTo: 30, roundingMethod: "ceil" });

// react-day-picker brings its own copy of date-fns, and only call products show a calendar.
const importCalendar = () => import("$app/components/ui/Calendar");
const Calendar = lazyWithRetry(importCalendar, (module) => module.Calendar);

// Offline, the import would fail and React.lazy would keep that failure for the rest of the visit.
const warmCalendar = () => {
  if (navigator.onLine) void fetchWithOneRetry(importCalendar).catch(() => {});
};

const CallDateAndTimeSelector = ({
  product,
  selectedOption,
  selectedStartTime: rawSelectedStartTime,
  onChange,
}: {
  product: Product;
  selectedOption: Option;
  selectedStartTime: string | null;
  onChange: ({ callStartTime }: { callStartTime: Date | null }) => void;
}) => {
  const [isLoading, setIsLoading] = React.useState(true);
  const [availabilities, setAvailabilities] = React.useState<CallAvailability[]>([]);

  const clientTimeZone = getClientTimeZone();
  const callDurationInMinutes = selectedOption.duration_in_minutes ?? 0;
  const selectedStartTime = rawSelectedStartTime ? new Date(rawSelectedStartTime) : undefined;
  const lastAvailability = availabilities.length > 0 ? availabilities[availabilities.length - 1] : null;

  useRunOnce(() => void loadAvailabilities());
  React.useEffect(() => {
    if (isLoading) return;
    if (selectedStartTime && isStartTimeAvailable(selectedStartTime)) return;
    onChange({ callStartTime: firstAvailableStartTime });
  }, [selectedOption, availabilities]);

  const loadAvailabilities = async () => {
    setIsLoading(true);
    const availabilities = await getRemainingCallAvailabilities(product.permalink);
    setAvailabilities(availabilities);
    setIsLoading(false);
  };

  const availabilitiesByDate = React.useMemo(
    () =>
      availabilities.reduce<Record<string, typeof availabilities>>((byDate, availability) => {
        eachDayOfInterval(interval(availability.start_time, availability.end_time)).forEach((date) => {
          (byDate[date.toDateString()] ??= []).push(availability);
        });
        return byDate;
      }, {}),
    [availabilities],
  );

  const getAvailableStartTimesByDate = (date: Date) => {
    const dayStart = startOfDay(date);
    const dayEnd = endOfDay(date);

    const availabilities = availabilitiesByDate[date.toDateString()] ?? [];
    const startTimes: Date[] = [];

    for (const availability of availabilities) {
      const earliestStartTime = max([availability.start_time, dayStart]);
      const roundedEarliestStartTime = roundToNearestDisplayTime(earliestStartTime);
      const latestStartTime = min([subMinutes(availability.end_time, callDurationInMinutes), dayEnd]);

      if (earliestStartTime > latestStartTime) {
        continue;
      }
      if (roundedEarliestStartTime > latestStartTime) {
        startTimes.push(earliestStartTime);
      } else {
        startTimes.push(...eachMinuteOfInterval(interval(roundedEarliestStartTime, latestStartTime), { step: 30 }));
      }
    }

    return startTimes;
  };

  const firstAvailableStartTime = React.useMemo(() => {
    const ascendingAvailableDates = Object.keys(availabilitiesByDate)
      .map((date) => new Date(date))
      .sort(compareAsc);
    for (const availableDate of ascendingAvailableDates) {
      const times = getAvailableStartTimesByDate(availableDate);
      if (times[0]) {
        return times[0];
      }
    }
    return null;
  }, [callDurationInMinutes, availabilities]);

  const dateAvailabilityCache = React.useMemo<Record<string, Record<number, boolean>>>(() => ({}), [availabilities]);
  const isAvailableOnDate = (date: Date) => {
    const dateString = date.toDateString();
    const cached = dateAvailabilityCache[dateString]?.[callDurationInMinutes];
    if (cached) return cached;

    const dayStart = startOfDay(date);
    const isAvailable =
      availabilitiesByDate[dateString]?.some((availability) => {
        const availabilityStart = max([availability.start_time, dayStart]);
        return differenceInMinutes(availability.end_time, availabilityStart) >= callDurationInMinutes;
      }) ?? false;

    return ((dateAvailabilityCache[dateString] ??= {})[callDurationInMinutes] = isAvailable);
  };

  const isStartTimeAvailable = (startTime: Date) => {
    const endTime = addMinutes(startTime, callDurationInMinutes);
    return availabilitiesByDate[startTime.toDateString()]?.find(
      (availability) => availability.start_time <= startTime && endTime <= availability.end_time,
    );
  };

  const setSelectedDateFromReactCalendar = (date: Date) =>
    onChange({ callStartTime: getAvailableStartTimesByDate(date)[0] ?? null });

  const availableDates = React.useMemo(
    () =>
      Object.keys(availabilitiesByDate)
        .map((date) => new Date(date))
        .filter((date) => isAvailableOnDate(date))
        .sort(compareAsc),
    [availabilitiesByDate, callDurationInMinutes],
  );
  const dateSelectId = React.useId();
  const timeGroupName = React.useId();
  const selectedDateValue = selectedStartTime ? format(selectedStartTime, "yyyy-MM-dd") : "";
  const calendarStartMonth = firstAvailableStartTime ?? new Date();

  if (firstAvailableStartTime === null && !isLoading) {
    return (
      <Alert role="status" variant="warning">
        {product.options.length > 1 ? "There are no available times for this option." : "There are no available times."}
      </Alert>
    );
  }

  return (
    <>
      <section>
        <h4
          style={{
            marginBottom: "var(--spacer-2)",
            display: "flex",
            alignItems: "center",
            justifyContent: "space-between",
          }}
        >
          <label htmlFor={dateSelectId}>Select a date</label>
          {isLoading ? <LoadingSpinner /> : null}
        </h4>
        <Fieldset>
          <Select
            id={dateSelectId}
            value={selectedDateValue}
            disabled={isLoading || availableDates.length === 0}
            onChange={(event) => {
              const [year, month, day] = event.target.value.split("-").map(Number);
              if (year === undefined || month === undefined || day === undefined) return;
              setSelectedDateFromReactCalendar(new Date(year, month - 1, day));
            }}
          >
            {availableDates.map((date) => {
              const value = format(date, "yyyy-MM-dd");
              return (
                <option key={value} value={value}>
                  {formatCallDate(date, { time: { hidden: true }, timeZone: { hidden: true } })}
                </option>
              );
            })}
          </Select>
          <FallbackOnError fallback={null}>
            <React.Suspense fallback={<CalendarPlaceholder month={calendarStartMonth} />}>
              <Calendar
                locale={{ code: "en-US" }}
                mode="single"
                selected={selectedStartTime}
                startMonth={calendarStartMonth}
                endMonth={lastAvailability ? new Date(lastAvailability.end_time) : new Date()}
                disabled={(date) => !isAvailableOnDate(date)}
                onSelect={(date) => {
                  if (date) setSelectedDateFromReactCalendar(date);
                }}
              />
            </React.Suspense>
          </FallbackOnError>
        </Fieldset>
      </section>
      {selectedStartTime ? (
        <section>
          <h4
            style={{
              display: "flex",
              alignItems: "center",
              justifyContent: "space-between",
              marginBottom: "var(--spacer-2)",
            }}
          >
            <span>Select a time</span>
            <span title={clientTimeZone.longFormattedName} suppressHydrationWarning>
              {clientTimeZone.shortFormattedName}
            </span>
          </h4>
          <fieldset className="grid grid-cols-2 gap-3 md:grid-flow-row">
            <legend className="sr-only">Select a time</legend>
            {getAvailableStartTimesByDate(selectedStartTime).map((time) => {
              const isSelected = isEqual(selectedStartTime, time);
              const label = formatCallDate(time, { date: { hidden: true }, timeZone: { hidden: true } });
              return (
                <Label
                  key={time.toISOString()}
                  className={`justify-center rounded-sm border px-4 py-3 has-focus-visible:outline-2 has-focus-visible:outline-offset-2 has-focus-visible:outline-accent ${
                    isSelected ? "border-indicator bg-background ring-1 ring-indicator" : "border-border"
                  }`}
                >
                  <input
                    type="radio"
                    className="sr-only"
                    name={timeGroupName}
                    value={time.toISOString()}
                    checked={isSelected}
                    onChange={() => onChange({ callStartTime: time })}
                  />
                  {label}
                </Label>
              );
            })}
          </fieldset>
        </section>
      ) : null}
      {selectedStartTime ? (
        <div role="status" aria-live="polite">
          <h4>
            You selected{" "}
            <strong>
              {formatCallDate(selectedStartTime, { date: { hideYear: true }, timeZone: { hidden: true } })}
            </strong>
          </h4>
        </div>
      ) : null}
    </>
  );
};

const PaymentOptionSelector = ({
  product,
  selection,
  onChange,
}: {
  product: Product;
  selection: PriceSelection;
  onChange: (selection: Partial<PriceSelection>) => void;
}) => {
  if (!product.installment_plan) return null;

  const fullPriceCents = selection.price.value ?? product.price_cents;

  return (
    <section>
      <h4 className="mb-2">Payment option</h4>
      <Tabs variant="buttons" role="radiogroup" aria-label="Payment option">
        <Tab isSelected={!selection.payInInstallments} asChild>
          <Button
            role="radio"
            aria-checked={!selection.payInInstallments}
            onClick={() => onChange({ payInInstallments: false })}
            className="items-start justify-start text-left"
          >
            <div>
              <strong>Pay in full</strong>
              <p>One-time payment</p>
            </div>
          </Button>
        </Tab>

        <Tab isSelected={selection.payInInstallments} asChild>
          <Button
            role="radio"
            aria-checked={selection.payInInstallments}
            onClick={() => onChange({ payInInstallments: true })}
            className="items-start justify-start text-left"
          >
            <div>
              <strong>Pay in {product.installment_plan.number_of_installments} installments</strong>
              <p>
                {formatInstallmentPaymentSchedule(
                  fullPriceCents,
                  buyerLocalContextFor(product),
                  product.installment_plan.number_of_installments,
                )}
              </p>
            </div>
          </Button>
        </Tab>
      </Tabs>
    </section>
  );
};

const MembershipLengthSelector = ({
  product,
  selection,
  onChange,
}: {
  product: Product;
  selection: PriceSelection;
  onChange: (selection: Partial<PriceSelection>) => void;
}) => {
  if (!product.membership_length_choice || !product.duration_in_months) return null;

  const renews = !!selection.renewsAfterDuration;

  return (
    <section>
      <h4 className="mb-2">Membership length</h4>
      <Tabs
        variant="buttons"
        role="radiogroup"
        aria-label="Membership length"
        // Side by side only where "automatically" fits on one line; the column is narrowest just above the lg breakpoint.
        className="md:grid-flow-row md:grid-cols-[repeat(auto-fit,minmax(min(10rem,100%),1fr))]"
      >
        <Tab isSelected={!renews} asChild>
          <Button
            role="radio"
            aria-checked={!renews}
            onClick={() => onChange({ renewsAfterDuration: false })}
            className="items-start justify-start text-left"
          >
            <div>
              <strong>Ends after {formatDurationInMonths(product.duration_in_months)}</strong>
              <p>You won't be charged after that</p>
            </div>
          </Button>
        </Tab>

        <Tab isSelected={renews} asChild>
          <Button
            role="radio"
            aria-checked={renews}
            onClick={() => onChange({ renewsAfterDuration: true })}
            className="items-start justify-start text-left"
          >
            <div>
              <strong>Renews automatically</strong>
              <p>Continues until you cancel</p>
            </div>
          </Button>
        </Tab>
      </Tabs>
    </section>
  );
};

export type ConfigurationSelectorHandle = {
  focusRequiredInput: () => void;
  scrollIntoView: (arg?: boolean | ScrollIntoViewOptions) => void;
};

export const ConfigurationSelector = React.forwardRef<
  ConfigurationSelectorHandle,
  {
    product: Product;
    selection: PriceSelection;
    setSelection?: React.Dispatch<React.SetStateAction<PriceSelection>> | undefined;
    discount: Discount | null;
    discountForSelection?: ((selection: PriceSelection) => Discount | null) | undefined;
    // The code that prices each previewed choice, when choices get different ones.
    rowDiscount?: ((selection: PriceSelection) => Discount | null) | undefined;
    // The discount for this selection is still being quoted, so its minimum price is not known yet.
    discountPending?: boolean | undefined;
    hidePrices?: boolean;
    pwywMinimumPriceCents?: number;
    // The product page's buy button divides the box amount by the code before sending it, so its box — and hint —
    // hold the amount after the code. Checkout puts the box amount on the item price and applies the code on top.
    pwywAmountIsAfterDiscount?: boolean;
    isGift?: boolean;
    showInstallmentPlan?: boolean;
    layout?: ConfigurationLayout;
    // For a page that writes its prices in another way than the store.
    formatPrice?: (cents: number) => string;
  }
>((props, ref) => {
  const {
    product,
    selection,
    setSelection,
    discount,
    discountForSelection,
    rowDiscount,
    discountPending = false,
    hidePrices,
    pwywMinimumPriceCents,
    pwywAmountIsAfterDiscount = false,
    isGift = false,
    showInstallmentPlan = false,
    layout = "cards",
    formatPrice,
  } = props;
  const update = (update: Partial<PriceSelection> | ((selection: PriceSelection) => Partial<PriceSelection>)) =>
    setSelection?.((prevSelection) => ({
      ...prevSelection,
      ...(typeof update === "function" ? update(prevSelection) : update),
    }));
  const previewDiscount = (previewSelection: PriceSelection) => {
    if (discountForSelection) return discountForSelection(previewSelection);
    return applySelection(product, rowDiscount ? rowDiscount(previewSelection) : discount, previewSelection)
      .applicableDiscount;
  };

  const selectedOption = product.options.find(({ id }) => id === selection.optionId) ?? null;
  const {
    basePriceCents,
    applicableDiscount,
    discountedPriceCents,
    pppDiscounted,
    isPWYW,
    maxQuantity,
    hasOptions,
    hasRentOption,
    hasMultipleRecurrences,
    hasConfigurableQuantity,
  } = applySelection(product, discount, selection, {
    discountConditionsVerified: !!discountForSelection,
    preserveOncePerCartAllocation: !!discountForSelection,
  });
  const configuredSuggestedPriceCents =
    (selectedOption && selection.recurrence
      ? selectedOption.recurrence_price_values?.[selection.recurrence]?.suggested_price_cents
      : product.pwyw?.suggested_price_cents) ?? 0;
  // CtaButton undoes PPP when PPP priced the selection, and the code otherwise, so the hint applies the same one.
  const hintDiscount = discountForSelection ? discountForSelection(selection) : applicableDiscount;
  const suggestedPriceCents = Math.max(
    !pwywAmountIsAfterDiscount
      ? configuredSuggestedPriceCents
      : pppDiscounted
        ? computeDiscountedPrice(configuredSuggestedPriceCents, null, product).value
        : computeSelectionDiscountedPrice(
            configuredSuggestedPriceCents,
            hintDiscount,
            { ...product, ppp_details: null },
            selection.quantity,
          ).value,
    pwywMinimumPriceCents ?? discountedPriceCents,
  );

  // A new option or recurrence resets the amount, unless no choice can change the minimum.
  const priceAfterChoice = (current: PriceSelection["price"]): PriceSelection["price"] =>
    product.pwyw?.default_price_cents == null ? { value: null, error: false } : current;

  const quantityInputUID = React.useId();

  const pwywInputRef = React.useRef<HTMLInputElement>(null);
  const recurrenceSelectId = React.useId();
  const rootRef = React.useRef<HTMLDivElement>(null);
  React.useImperativeHandle(ref, () => ({
    focusRequiredInput: () => {
      const optionRadio = rootRef.current?.querySelector<HTMLElement>(
        "[data-option-picker] [role='radio']:not([disabled])",
      );
      if (needsOptionChoice(product, selection) && optionRadio) {
        optionRadio.focus();
        return;
      }
      pwywInputRef.current?.focus();
    },
    scrollIntoView: (arg?: boolean | ScrollIntoViewOptions) => {
      // The wrapper is display: contents, so it has no box of its own to scroll to — aim at the
      // option picker when there is one, else the first control inside.
      const root = rootRef.current;
      const target = root?.querySelector("[data-option-picker]") ?? root?.firstElementChild;
      if (!target) return;
      scrollIntoView(target, arg ?? { block: "nearest" });
    },
  }));
  // Fetched now, the calendar is ready when the buyer picks a duration.
  React.useEffect(() => {
    if (product.native_type === "call") warmCalendar();
  }, [product.native_type]);
  const buyerCurrencyCode = currencyCodeList.find((code) => code === product.buyer_currency) ?? null;
  const checkPrice = () =>
    update(({ price }) => ({
      price: { ...price, error: (price.value ?? 0) < (pwywMinimumPriceCents ?? discountedPriceCents) },
    }));
  // A blur while the discount is being quoted checks the amount once the quote gives the real minimum.
  const [checkPriceWhenQuoted, setCheckPriceWhenQuoted] = React.useState(false);
  React.useEffect(() => {
    if (!checkPriceWhenQuoted || discountPending) return;
    setCheckPriceWhenQuoted(false);
    checkPrice();
  }, [checkPriceWhenQuoted, discountPending]);
  const pwywInput = (
    <PWYWInput
      currencyCode={product.currency_code}
      cents={selection.price.value}
      onChange={(newPriceCents) => {
        setCheckPriceWhenQuoted(false);
        update({ price: { value: newPriceCents, error: false } });
      }}
      onBlur={() => (discountPending ? setCheckPriceWhenQuoted(true) : checkPrice())}
      suggestedPriceCents={suggestedPriceCents}
      hasError={selection.price.error}
      hideLabel={product.native_type === "coffee"}
      buyerLocal={
        buyerCurrencyCode && product.buyer_local_currency_rate != null
          ? { currencyCode: buyerCurrencyCode, rate: product.buyer_local_currency_rate }
          : null
      }
      ref={pwywInputRef}
    />
  );

  if (product.native_type === "coffee") {
    if (product.options.length === 1)
      return (
        <div ref={rootRef} className="contents max-sm:[&>*]:scroll-mt-28">
          {pwywInput}
        </div>
      );
    return (
      <div ref={rootRef} className="contents max-sm:[&>*]:scroll-mt-28">
        <Tabs
          variant="buttons"
          role="radiogroup"
          aria-label="Amount"
          className="md:grid-flow-row"
          style={{ gridTemplateColumns: "repeat(auto-fit, minmax(min(6rem, 100%), 1fr))" }}
        >
          {product.options.map((option) => {
            const isSelected = selection.optionId === option.id;
            return (
              <Tab key={option.id} isSelected={isSelected} asChild>
                <Button
                  role="radio"
                  aria-checked={isSelected}
                  onClick={() =>
                    setSelection?.({
                      ...selection,
                      optionId: option.id,
                      price: { value: option.price_difference_cents ?? 100, error: false },
                    })
                  }
                  className="justify-center"
                >
                  {formatBuyerLocalOrSetPrice(option.price_difference_cents ?? 0, buyerLocalContextFor(product), {
                    symbolFormat: "short",
                  })}
                </Button>
              </Tab>
            );
          })}
          <Tab isSelected={selection.optionId === null} asChild>
            <Button
              role="radio"
              aria-checked={selection.optionId === null}
              onClick={() =>
                setSelection?.({
                  ...selection,
                  optionId: null,
                  price: priceAfterChoice(selection.price),
                })
              }
              className="justify-center"
            >
              Other
            </Button>
          </Tab>
        </Tabs>
        {selection.optionId === null ? pwywInput : null}
      </div>
    );
  }

  const optionPurchasable = (option: Option) =>
    option.quantity_left !== 0 &&
    !(
      product.is_tiered_membership &&
      !!selection.recurrence &&
      !option.recurrence_price_values?.[selection.recurrence]
    );
  const purchasableOptions = product.options.filter(optionPurchasable);
  const purchasableOptionPrices = purchasableOptions.map(
    (option) => basePriceCents + computeOptionPrice(option, selection.recurrence),
  );
  const membershipSoldOut =
    product.is_tiered_membership &&
    product.options.length > 0 &&
    product.options.every((option) => option.quantity_left === 0);

  // Options are priced for the length the buyer picked: a membership that lasts one billing period
  // reads "once" when it ends and "a year" when it renews.
  const optionProduct = {
    ...product,
    duration_in_months: durationForSelection(product, selection.renewsAfterDuration),
  };

  const recurrenceSelect =
    hasMultipleRecurrences && product.recurrences ? (
      <TypeSafeOptionSelect
        {...(layout === "rows"
          ? { id: recurrenceSelectId, wrapperClassName: "min-w-40 shrink-0" }
          : { "aria-label": isGift ? "Gift duration" : "Recurrence" })}
        value={selection.recurrence ?? ""}
        onChange={(recurrence) =>
          update(({ price }) => ({ recurrence: recurrence || null, price: priceAfterChoice(price) }))
        }
        options={product.recurrences.enabled.map(({ recurrence }) => ({
          id: recurrence,
          label: isGift ? recurrenceDurationLabels[recurrence] : recurrenceNames[recurrence],
        }))}
      />
    ) : null;

  return (
    <div ref={rootRef} className="contents max-sm:[&>*]:scroll-mt-28">
      {layout === "rows" && recurrenceSelect ? (
        <ManageRow
          title={<label htmlFor={recurrenceSelectId}>{isGift ? "Gift duration" : "Billing period"}</label>}
          detail={null}
        >
          {recurrenceSelect}
        </ManageRow>
      ) : (
        recurrenceSelect
      )}
      {hasRentOption && product.rental ? (
        <Tabs
          variant="buttons"
          role="radiogroup"
          aria-label="Rent or buy"
          className="md:grid-flow-row"
          style={{ gridTemplateColumns: "repeat(auto-fit, minmax(min(15rem, 100%), 1fr))" }}
          itemProp="offers"
          itemType="https://schema.org/AggregateOffer"
          itemScope
        >
          <OptionRadioButton
            selected={selection.rent}
            onClick={() => update({ rent: true })}
            priceCents={hasOptions ? null : product.rental.price_cents}
            name="Rent"
            description="Your rental will be available for 30 days. Once started, you’ll have 72 hours to watch it as much as you’d like!"
            currencyCode={product.currency_code}
            isPWYW={!!product.pwyw}
            discount={previewDiscount({ ...selection, rent: true })}
            product={optionProduct}
            quantity={selection.quantity}
            hidePrice={hidePrices}
          />
          <OptionRadioButton
            selected={!selection.rent}
            onClick={() => update({ rent: false })}
            priceCents={hasOptions ? null : product.price_cents}
            name="Buy"
            description="Watch as many times as you want, forever."
            currencyCode={product.currency_code}
            isPWYW={!!product.pwyw}
            discount={previewDiscount({ ...selection, rent: false })}
            product={optionProduct}
            quantity={selection.quantity}
            hidePrice={hidePrices}
          />
        </Tabs>
      ) : null}
      {hasOptions && hasRentOption ? <hr /> : null}
      {hasOptions ? (
        <div data-option-picker>
          <Tabs
            variant="buttons"
            role="radiogroup"
            aria-label={optionSetLabel(product)}
            className="md:grid-flow-row"
            style={
              layout === "rows" ? undefined : { gridTemplateColumns: "repeat(auto-fit, minmax(min(15rem, 100%), 1fr))" }
            }
            itemProp="offers"
            itemType="https://schema.org/AggregateOffer"
            itemScope
          >
            {product.options
              .filter((option) => !(product.hide_sold_out_variants && option.quantity_left === 0))
              .map((option) => (
                <OptionRadioButton
                  key={option.id}
                  disabled={
                    option.quantity_left === 0 ||
                    (product.is_tiered_membership &&
                      !!selection.recurrence &&
                      !option.recurrence_price_values?.[selection.recurrence])
                  }
                  selected={option.id === selection.optionId}
                  onClick={() => {
                    if (option.id === selection.optionId) return;
                    update(({ price }) => ({ optionId: option.id, price: priceAfterChoice(price) }));
                  }}
                  priceCents={basePriceCents + computeOptionPrice(option, selection.recurrence)}
                  name={option.name}
                  description={option.description}
                  quantityLeft={option.quantity_left}
                  currencyCode={product.currency_code}
                  isPWYW={product.is_tiered_membership ? option.is_pwyw : !!product.pwyw}
                  status={option.status}
                  discount={previewDiscount({
                    ...selection,
                    optionId: option.id,
                    price: priceAfterChoice(selection.price),
                  })}
                  recurrence={selection.recurrence}
                  isGift={isGift}
                  product={optionProduct}
                  quantity={selection.quantity}
                  hidePrice={
                    hidePrices ||
                    (product.is_tiered_membership &&
                      !!selection.recurrence &&
                      !option.recurrence_price_values?.[selection.recurrence])
                  }
                  includeInOffer={optionPurchasable(option)}
                  layout={layout}
                  formatPrice={formatPrice}
                />
              ))}
            <div itemProp="offerCount" className="hidden">
              {purchasableOptions.length}
            </div>
            {membershipSoldOut ? (
              <div itemProp="availability" className="hidden">
                https://schema.org/SoldOut
              </div>
            ) : null}
            {purchasableOptionPrices.length > 0 ? (
              <div itemProp="lowPrice" className="hidden">
                {formatPriceCentsWithoutCurrencySymbol(product.currency_code, Math.min(...purchasableOptionPrices))}
              </div>
            ) : null}
            <div itemProp="priceCurrency" className="hidden">
              {product.currency_code}
            </div>
          </Tabs>
        </div>
      ) : null}
      {isPWYW ? pwywInput : null}
      {product.native_type === "call" && selectedOption ? (
        <CallDateAndTimeSelector
          product={product}
          selectedOption={selectedOption}
          selectedStartTime={selection.callStartTime}
          onChange={({ callStartTime }) =>
            update({ callStartTime: callStartTime ? callStartTime.toISOString() : null })
          }
        />
      ) : null}
      {hasConfigurableQuantity ? (
        <Fieldset>
          <FieldsetTitle>
            <Label htmlFor={quantityInputUID}>{product.is_multiseat_license ? "Seats" : "Quantity"}</Label>
          </FieldsetTitle>
          <NumberInput onChange={(quantity) => update({ quantity: quantity ?? 0 })} value={selection.quantity}>
            {(props) => <Input type="number" id={quantityInputUID} {...props} min={1} max={maxQuantity ?? undefined} />}
          </NumberInput>
        </Fieldset>
      ) : null}
      {isGift ? null : <MembershipLengthSelector product={product} selection={selection} onChange={update} />}
      {showInstallmentPlan && product.installment_plan ? (
        <PaymentOptionSelector product={product} selection={selection} onChange={update} />
      ) : null}
    </div>
  );
});
ConfigurationSelector.displayName = "ConfigurationSelector";
