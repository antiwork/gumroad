import { X } from "@boxicons/react";
import * as React from "react";

import { isWalletPaymentElementType } from "$app/data/card_payment_method_data";
import type { SurchargesResponse } from "$app/data/customer_surcharge";
import { computeOfferDiscount } from "$app/data/offer_code";
import { recommendedProductsHeading } from "$app/data/recommended_products";
import { CardProduct, COMMISSION_DEPOSIT_PROPORTION } from "$app/parsers/product";
import { isOpenTuple } from "$app/utils/array";
import { classNames } from "$app/utils/classNames";
import { findCurrencyByCode, isCurrencyCode } from "$app/utils/currency";
import { formatCallDate } from "$app/utils/date";
import { variantLabel } from "$app/utils/labels";
import {
  formatAmountPerRecurrence,
  durationForSelection,
  formatDurationInMonths,
  isSingleChargeDuration,
  recurrenceNames,
  recurrenceDurationLabels,
  renewalReminderNotice,
} from "$app/utils/recurringPricing";

import { Button, NavigationButton } from "$app/components/Button";
import {
  CartItem,
  CartItemFooter,
  CartItemMain,
  CartItemMedia,
  CartItemTitle,
  CartItemList,
  CartItemEnd,
  CartItemQuantity,
  CartItemActions,
} from "$app/components/CartItemList";
import { useCheckoutAppearance } from "$app/components/Checkout/checkoutTheme";
import { CompletedPurchaseNotice } from "$app/components/Checkout/CompletedPurchaseNotice";
import { type CompletedPurchase } from "$app/components/Checkout/completedPurchaseStore";
import { useHoldsBackReady } from "$app/components/Checkout/EmbeddedCheckoutFrame";
import { GiftForm } from "$app/components/Checkout/GiftForm";
import { PaymentForm } from "$app/components/Checkout/PaymentForm";
import { useFieldError } from "$app/components/Checkout/useFieldError";
import { Popover, PopoverAnchor, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { PriceInput } from "$app/components/PriceInput";
import { Card } from "$app/components/Product/Card";
import {
  applySelection,
  ConfigurationSelector,
  PriceSelection,
  computeSelectionDiscountedPrice,
  withConfiguredOncePerCartAmount,
} from "$app/components/Product/ConfigurationSelector";
import { Thumbnail } from "$app/components/Product/Thumbnail";
import { showAlert } from "$app/components/server-components/Alert";
import { Skeleton } from "$app/components/Skeleton";
import { Alert } from "$app/components/ui/Alert";
import { Avatar } from "$app/components/ui/Avatar";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { PageHeader } from "$app/components/ui/PageHeader";
import { Pill } from "$app/components/ui/Pill";
import { Placeholder, PlaceholderImage } from "$app/components/ui/Placeholder";
import { ProductCardGrid } from "$app/components/ui/ProductCardGrid";
import { Select } from "$app/components/ui/Select";
import { Tab, Tabs } from "$app/components/ui/Tabs";
import { useRunOnce } from "$app/components/useRunOnce";
import { WithTooltip } from "$app/components/WithTooltip";

import {
  type CheckoutLocalCurrencyFormat,
  formatCheckoutPrice,
  formatPresentmentCents,
  getCheckoutBuyerCurrencyDisplay,
  getCheckoutListedCurrencyAmounts,
  getCheckoutListedCurrencyDisplay,
  getCheckoutPresentmentAmounts,
  getMatchingDirectListedAllocations,
  isRecurringUpiPaymentConfig,
  summaryAmountsAreAllWhole,
  toBuyerCurrencyCents,
  toCanonicalCents,
} from "./buyerCurrencyDisplay";
import {
  type CartState,
  checkoutDiscount,
  convertToUSD,
  hasFreeTrial,
  getDiscountedPrice,
  itemRequiresShipping,
  type CartItem as CartItemProps,
  findCartItem,
} from "./cartState";
import {
  canDisplayBuyerCurrencyQuote,
  paySurfaceChargesListedCurrency,
  computeTip,
  computeTipForListedLines,
  computeTipForPrice,
  getDisplayedUsingSavedCard,
  getErrors,
  getConfiguredDirectListedCurrency,
  getFutureInstallmentsTotal,
  getSelectableDirectListedCurrency,
  getShippingCountryCodes,
  getTotalPriceFromProducts,
  getPaymentSplit,
  getTotalPriceFromSurcharges,
  getUnshippableProducts,
  isProcessing,
  isTippingEnabled,
  PayRecapContext,
  saveCardSuppressesBuyerCurrencyQuote,
  useState,
} from "./payment";

import placeholder from "$assets/images/placeholders/checkout.png";

// The name a buyer in this country knows the consumption tax by. The same mapping lives in Ruby as
// Compliance::Countries::TAX_NAME_BY_COUNTRY_CODE (lib/utilities/compliance/countries.rb), which is
// what receipts and invoices use — keep the two in sync so the checkout page and the receipt do not
// name the same tax differently.
const nameOfSalesTaxForCountry = (countryCode: string) => {
  switch (countryCode) {
    case "US":
      return "Sales tax";
    case "CA":
      return "Tax";
    case "AU":
    case "IN":
    case "NZ":
    case "SG":
      return "GST";
    case "MY":
      return "Service tax";
    case "JP":
      return "CT";
    default:
      return "VAT";
  }
};

// The same `display_format` the surcharge endpoint builds its menu labels from, so the notice
// names a currency exactly as the picker does.
const currencyLabel = (code: string) =>
  isCurrencyCode(code) ? findCurrencyByCode(code).displayFormat : code.toUpperCase();

// `surcharges` is the summary's quote, which during a currency change is the one the change
// replaced (see `summarySurcharges` below). Reading the menu off the live surcharge state instead
// would empty it for the length of the round trip, unmounting the select the buyer is focused in.
const CurrencyPicker = ({
  configuredDirectListedCurrency,
  selectableDirectListedCurrency,
  isListedCurrency,
  surcharges,
  isRequoting,
}: {
  configuredDirectListedCurrency: string | null;
  selectableDirectListedCurrency: string | null;
  isListedCurrency: boolean;
  surcharges: SurchargesResponse | null;
  isRequoting: boolean;
}) => {
  const [state, dispatch] = useState();
  const uid = React.useId();
  const availableOptions = surcharges?.available_buyer_currencies ?? [];
  const directListedCurrencyOptionAvailable =
    configuredDirectListedCurrency !== null && selectableDirectListedCurrency === configuredDirectListedCurrency;
  const directListedUsdOptionAvailable =
    configuredDirectListedCurrency !== null && availableOptions.some((option) => option.code === "usd");
  const directListedUsdFallbackAvailable =
    directListedUsdOptionAvailable &&
    !directListedCurrencyOptionAvailable &&
    state.buyerCurrency?.toLowerCase() === "usd";
  const options = configuredDirectListedCurrency
    ? availableOptions.filter(
        (option) =>
          option.code === "usd" ||
          (directListedCurrencyOptionAvailable && option.code === configuredDirectListedCurrency),
      )
    : availableOptions;
  const detected = surcharges?.detected_buyer_currency ?? null;
  const quoted = surcharges?.buyer_currency_quote?.currency ?? null;
  // Unset buyerCurrency is the listed-currency default on this lane (mount treats
  // `null !== "usd"` as listed). Prefer that over GeoIP / options[0] or the picker
  // shows USD while the summary and Payment Element stay CAD.
  // On the general quote lane, a non-USD selection is real only when this response carries its
  // quote. The settlement menu can still list a currency that this cart cannot quote, so using the
  // menu alone would leave that currency selected beside canonical USD totals.
  const preferred = configuredDirectListedCurrency
    ? (state.buyerCurrency ?? selectableDirectListedCurrency ?? detected ?? "usd")
    : isRequoting
      ? (state.buyerCurrency ?? quoted ?? "usd")
      : state.buyerCurrency === "usd"
        ? "usd"
        : (quoted ?? "usd");
  const value = options.some((option) => option.code === preferred)
    ? preferred
    : detected && options.some((option) => option.code === detected)
      ? detected
      : (options[0]?.code ?? "usd");
  const canChooseCurrency =
    (options.length >= 2 || directListedUsdFallbackAvailable) &&
    state.paymentMethod === "card" &&
    !isWalletPaymentElementType(state.paymentElementType) &&
    (configuredDirectListedCurrency
      ? directListedCurrencyOptionAvailable || directListedUsdFallbackAvailable
      : canDisplayBuyerCurrencyQuote(state) && !saveCardSuppressesBuyerCurrencyQuote(state) && !isListedCurrency);

  React.useEffect(() => {
    if (!canChooseCurrency || state.buyerCurrency == null || state.buyerCurrency === value) return;

    dispatch({ type: "set-value", buyerCurrency: value });
  }, [canChooseCurrency, dispatch, state.buyerCurrency, value]);

  // General FX quotes stay unavailable on wallet, non-card, save-card, and listed-currency paths.
  // A direct-listed card selector is narrower: it is available only while the current cart can
  // charge either canonical USD or the configured listed currency.
  if (!canChooseCurrency) return null;

  return (
    // Carries its own cell chrome so the summary box shows no stray divider when this returns null.
    <div className="grid gap-4 border-t border-border p-4 sm:p-5">
      <Fieldset>
        <FieldsetTitle>
          <Label htmlFor={uid}>Currency</Label>
        </FieldsetTitle>
        <Select
          id={uid}
          value={value}
          // Only a payment in flight disables this. A re-quote does not: taking the control the
          // buyer is holding focus in out of reach is the behaviour being fixed here.
          disabled={isProcessing(state)}
          onChange={(e) => dispatch({ type: "set-value", buyerCurrency: e.target.value })}
        >
          {options.map((option) => (
            <option key={option.code} value={option.code}>
              {option.label}
              {option.code === detected ? " — detected" : ""}
            </option>
          ))}
        </Select>
      </Fieldset>
      {/* Always rendered so the live region exists before the text lands in it. */}
      <div role="status" className="text-muted empty:hidden">
        {isRequoting ? "Updating total…" : ""}
      </div>
    </div>
  );
};

// Its own cell rather than part of CurrencyPicker: a refused currency is usually one the server
// then withdraws from the menu, which can leave a single currency and unmount the picker — the
// place the buyer most needs to be told why their choice did not take.
const CurrencyRefusalNotice = ({ summaryCurrencyCode }: { summaryCurrencyCode: string }) => {
  const [state] = useState();
  const unavailable = state.unavailableBuyerCurrency;
  if (!unavailable) return null;

  return (
    <div className="border-t border-border p-4 sm:p-5">
      <Alert variant="warning">
        We can't charge this cart in {currencyLabel(unavailable)}, so the total is in{" "}
        {currencyLabel(summaryCurrencyCode)}.
      </Alert>
    </div>
  );
};

const joinNames = (names: string[]) =>
  names.length > 2 ? `${names.slice(0, -1).join(", ")}, and ${names[names.length - 1]}` : names.join(" and ");

// Each code is its own throttled request, so a link can bring only so many.
const MAX_LINK_DISCOUNT_CODES = 10;

const linkDiscountCodes = (url: URL, several: boolean) => {
  if (!several) {
    const code = url.searchParams.get("code");
    return code ? [code] : [];
  }
  const codes = new Map<string, string>();
  for (const value of url.searchParams.getAll("code")) {
    const code = value.trim();
    if (code && !codes.has(code.toLowerCase())) codes.set(code.toLowerCase(), code);
  }
  return [...codes.values()].slice(0, MAX_LINK_DISCOUNT_CODES);
};

const removeCartItem = (cart: CartState, item: CartItemProps, updateCart: (updated: Partial<CartState>) => void) => {
  const newItems = cart.items.filter((i) => i !== item);
  updateCart({
    discountCodes: cart.discountCodes.filter(({ products }) =>
      Object.keys(products).some((permalink) => newItems.some((item) => item.product.permalink === permalink)),
    ),
    items: newItems.map(({ accepted_offer, ...rest }) => ({
      ...rest,
      accepted_offer: accepted_offer?.original_product_id === item.product.id ? null : (accepted_offer ?? null),
    })),
  });
};

export const Checkout = ({
  discoverUrl,
  cart,
  updateCart,
  recommendedProducts,
  recommendationsAbovePaymentForm = false,
  soldOutArrival,
  completedPurchase,
  ownedInCart = [],
  shareUrl = null,
  embedded = false,
  severalLinkCodes = false,
  emptyCartStoreLink = false,
  refusal = null,
}: {
  discoverUrl: string;
  cart: CartState;
  updateCart: (updated: Partial<CartState>) => void;
  recommendedProducts?: CardProduct[] | null;
  // Experiment arm: on phones the row sits above the payment form, in a slot that holds its height
  // while the products load so the form does not move.
  recommendationsAbovePaymentForm?: boolean;
  // Set when a legacy /checkout link named a tier that is closed or sold out, so nothing was added.
  soldOutArrival?: { message: string; url: string } | null;
  completedPurchase?: CompletedPurchase | null;
  // Filtered against the live cart, so removing a line clears its warning.
  ownedInCart?: { permalink: string; option_id: string | null; name: string }[];
  // What the in-app browser notice's "Copy link" copies; the current address when null.
  shareUrl?: string | null;
  // In a frame on the seller's site, which has its own header and its own way out.
  embedded?: boolean;
  // A link can repeat `code`, one for each discount. Off, only the first one counts.
  severalLinkCodes?: boolean;
  // An emptied cart leads back to the store it came from. Off, it always leads to Discover.
  emptyCartStoreLink?: boolean;
  // Why the last payment in a frame was refused.
  refusal?: string | null;
}) => {
  // Every seller the cart has held on this page, because an emptied cart no longer names its own.
  const sellersSeenRef = React.useRef(new Map<string, CartItemProps["product"]["creator"]>());
  for (const { product } of cart.items) sellersSeenRef.current.set(product.creator.id, product.creator);
  const [onlySeller, ...otherSellers] = sellersSeenRef.current.values();
  const emptiedStore =
    emptyCartStoreLink && cart.items.length === 0 && otherSellers.length === 0 ? (onlySeller ?? null) : null;
  // A saved cart without a return address holds an empty string, not null.
  const continueShoppingUrl = cart.returnUrl || (emptiedStore?.profile_url ?? discoverUrl);

  const ownedLines = cart.items.flatMap((item) => {
    const owned = ownedInCart.find(
      ({ permalink, option_id }) =>
        permalink === item.product.permalink && (option_id ?? null) === (item.option_id ?? null),
    );
    return owned ? [{ item, name: owned.name, charged: getDiscountedPrice(cart, item).price !== 0 }] : [];
  });
  const ownedNames = [...new Set(ownedLines.map(({ name }) => name))];
  const chargedNames = [...new Set(ownedLines.filter(({ charged }) => charged).map(({ name }) => name))];
  const secondChargeNotice =
    chargedNames.length === 0
      ? ""
      : chargedNames.length === ownedNames.length
        ? " Checking out charges you again."
        : ` Checking out charges you again for ${joinNames(chargedNames)}.`;
  const [state] = useState();
  const [newDiscountCode, setNewDiscountCode] = React.useState("");
  const [loadingDiscount, setLoadingDiscount] = React.useState(false);

  const isGift = state.gift != null;
  const compact = useCheckoutAppearance()?.compact ?? false;

  async function applyDiscounts(codes: string[], fromUrl = false) {
    setLoadingDiscount(true);
    const products = Object.fromEntries(
      cart.items.map((item, index) => [
        index,
        { permalink: item.product.permalink, quantity: item.quantity, variant_external_id: item.option_id ?? "" },
      ]),
    );
    // computeOfferDiscount never rejects: a failed request comes back as a refusal of its own code.
    const results = await Promise.all(
      codes.map(async (code) => ({ code, discount: await computeOfferDiscount({ code, products }) })),
    );

    const applied: CartState["discountCodes"] = [];
    const coveredProducts = new Set<string>();
    // Each message with the codes it is about, so codes with the same problem share one sentence.
    const errors = new Map<string, string[]>();
    const warnings = new Map<string, string[]>();
    const report = (messages: Map<string, string[]>, code: string, message: string) =>
      messages.set(message, [...(messages.get(message) ?? []), code]);
    let clearInput = false;

    for (const { code, discount } of results) {
      if (!discount.valid) {
        report(errors, code, discount.error_message);
        continue;
      }
      const entries = Object.entries(discount.products_data).flatMap(([permalink, value]) => {
        const applicable = checkoutDiscount(value, isGift);
        return applicable ? [[permalink, applicable] as const] : [];
      });
      if (entries.length === 0 && isGift) {
        report(errors, code, "Discount not applied. It's for existing customers and can't be used on a gift.");
        continue;
      }
      const pppDiscountGreaterCount = entries.reduce((acc, [permalink, discount]) => {
        const item = cart.items.find(({ product }) => product.permalink === permalink);
        const configuredDiscount = withConfiguredOncePerCartAmount(discount);
        return item && computeSelectionDiscountedPrice(item.price, configuredDiscount, item.product, item.quantity).ppp
          ? acc + 1
          : acc;
      }, 0);
      clearInput = true;
      if (pppDiscountGreaterCount === entries.length) {
        report(errors, code, "Discount not applied. You already get a larger one for your country.");
        continue;
      }
      if (pppDiscountGreaterCount > 0)
        report(
          warnings,
          code,
          "Discount not applied to some products. They already have a larger one for your country.",
        );
      if (discount.notice) report(warnings, code, discount.notice);
      applied.push({ code, products: discount.products_data, fromUrl });
      for (const [permalink] of entries) coveredProducts.add(permalink);
    }

    if (applied.length > 0) {
      const appliedCodes = new Set(applied.map(({ code }) => code));
      updateCart({
        // Codes applied together keep every product they cover: the larger discount wins on each line,
        // as it does when the server quotes the saved cart.
        discountCodes: [
          ...applied,
          ...cart.discountCodes
            .map((item) => ({
              ...item,
              products: Object.fromEntries(
                Object.entries(item.products).filter(([permalink]) => !coveredProducts.has(permalink)),
              ),
            }))
            .filter((item) => !appliedCodes.has(item.code) && Object.keys(item.products).length > 0),
        ],
      });
    }
    if (clearInput) setNewDiscountCode("");

    // One showAlert, because the toast is a single slot: a second call replaces the first before it paints.
    const messages = [...errors, ...warnings].map(([message, about]) =>
      codes.length > 1 ? `${joinNames(about)}: ${message}` : message,
    );
    if (messages.length > 0) showAlert(messages.join(" "), applied.length > 0 ? "warning" : "error");

    setLoadingDiscount(false);
  }

  useRunOnce(() => {
    const url = new URL(window.location.href);
    const codes = linkDiscountCodes(url, severalLinkCodes);
    if (codes.length > 0) {
      void applyDiscounts(codes, true);
      // The frame keeps its address, so a reload opens the same checkout.
      if (embedded) return;
      url.searchParams.delete("code");
      window.history.replaceState(window.history.state, "", url.toString());
    }
  });

  const discount = cart.items.reduce(
    (sum, item) =>
      sum +
      convertToUSD(
        item,
        hasFreeTrial(item, isGift) ? 0 : item.price * item.quantity - getDiscountedPrice(cart, item).price,
      ),
    0,
  );

  const discountInputDisabled = loadingDiscount || isProcessing(state);
  const subtotal =
    cart.items.reduce(
      (sum, item) => sum + Math.round(hasFreeTrial(item, isGift) ? 0 : convertToUSD(item, item.price) * item.quantity),
      0,
    ) + computeTip(state);

  // The quote the summary renders from. While a currency change or tip edit is being re-quoted,
  // that is the quote the change replaced, so the card keeps its rows — and the currency format
  // of the input the buyer is editing — instead of folding or briefly reverting to USD.
  // Everything that gates paying still reads `state.surcharges` (isSubmitDisabled, the Element
  // amount, the submitted quote token), so no amount shown from here can be charged.
  const summarySurcharges =
    state.surcharges.type === "loaded" ? state.surcharges.result : (state.buyerCurrencyRemint?.surcharges ?? null);
  // No quote is requested until the buyer picks a country the cart ships to, and an item that ships
  // nowhere blocks paying with the country still set (only its quote is refused), so both cases show
  // the instruction instead of amounts nobody can be charged.
  const unshippableProductCount = getUnshippableProducts(state).length;
  const awaitingBuyerAction =
    unshippableProductCount > 0 || (state.country === "" && getShippingCountryCodes(state).size > 0);
  // Only while a replacement is actually in flight. An errored fetch keeps the snapshot on screen
  // (it is the quote the buyer was returned to) but nothing is coming, so the summary must stop
  // saying it is working.
  const quoteInFlight =
    !awaitingBuyerAction && (state.surcharges.type === "pending" || state.surcharges.type === "loading");
  const isRequoting = quoteInFlight && summarySurcharges !== null;
  // The first quote fills the Subtotal and Total rows. Holding their space while it loads keeps the
  // payment form below from jumping when it lands, which on phones is mid-tap on the email field.
  const awaitingFirstQuote = quoteInFlight && summarySurcharges === null;
  useHoldsBackReady(awaitingFirstQuote);

  const total = getTotalPriceFromSurcharges(summarySurcharges);
  const visibleDiscounts = cart.discountCodes.filter((code) => {
    if (!code.fromUrl && !isGift) return true;
    return Object.values(code.products).some((value) => {
      const discount = checkoutDiscount(value, isGift);
      if (!discount) return false;
      return (
        !code.fromUrl ||
        (discount.type === "fixed"
          ? (discount.once_per_cart_amount_cents ?? discount.cents) > 0
          : discount.percents > 0)
      );
    });
  });

  const commissionTotal = cart.items
    .filter((item) => item.product.native_type === "commission")
    .reduce((sum, item) => sum + getDiscountedPrice(cart, item).price, 0);
  const commissionCompletionTotal =
    (commissionTotal + (computeTipForPrice(state, commissionTotal) ?? 0)) * (1 - COMMISSION_DEPOSIT_PROPORTION);

  // The full tip amount is charged upfront for installment plans. Shared with the wallet payment
  // sheets (getChargeTodayPrice) so the sheet total always matches the "Payment today" row.
  const futureInstallmentsWithoutTipsTotal = getFutureInstallmentsTotal(state);

  const paymentSplit = getPaymentSplit({
    total: total ?? 0,
    serverChargeTotal: summarySurcharges?.charge_canonical_total_cents,
    serverCommissionCompletionTotal: summarySurcharges?.commission_completion_canonical_total_cents,
    commissionCompletionTotal,
    futureInstallmentsTotal: futureInstallmentsWithoutTipsTotal,
    hasPreorder: state.products.some((item) => item.isPreorder),
  });

  const displayTipSelector = isTippingEnabled(state);
  const configuredDirectListedCurrency = getConfiguredDirectListedCurrency(state);
  // The surface the summary renders as of, for the same reason `summarySurcharges` above renders
  // the held quote: a surface switch's snapshot was quoted on the previous surface, and reading
  // the listed-vs-USD display off the new one flips the held total the moment the toggle moves.
  const displayedUsingSavedCard = getDisplayedUsingSavedCard(state);
  const selectableDirectListedCurrency = getSelectableDirectListedCurrency(state, {
    usingSavedCard: displayedUsingSavedCard,
  });
  // Recurring UPI is a server-selected INR registration lane: the Element amount and mount
  // currency already pin INR (see getStripePaymentElementAmount), so neither a stored USD
  // preference nor an FX quote may repaint the summary in another currency.
  const recurringUpiRegistration = isRecurringUpiPaymentConfig(state.checkoutPayment);
  const buyerCurrencyDisplay =
    configuredDirectListedCurrency || recurringUpiRegistration || !canDisplayBuyerCurrencyQuote(state)
      ? null
      : getCheckoutBuyerCurrencyDisplay(summarySurcharges, {
          cartPermalinks: cart.items.map((item) => item.product.permalink),
          willSaveCard: saveCardSuppressesBuyerCurrencyQuote(state),
          paymentMethod: state.paymentMethod,
        });
  // A cart that is quoted with an installment plan holds nothing else, so what its total leaves after today's
  // charge is the later installments with their tax.
  const futureInstallmentsPresentmentCents =
    buyerCurrencyDisplay && futureInstallmentsWithoutTipsTotal > 0
      ? buyerCurrencyDisplay.presentmentTotalCents - buyerCurrencyDisplay.chargePresentmentTotalCents
      : null;
  // The buyer-currency amounts every row of the table renders from, so the visible numbers
  // sum exactly to the locked total the buyer is charged. An unusable allocation makes
  // buyerCurrencyDisplay null above, keeping every row and the submitted token canonical.
  const presentmentAmounts = getCheckoutPresentmentAmounts(
    buyerCurrencyDisplay,
    cart.items.map((item) => ({
      permalink: item.product.permalink,
      discountCents: convertToUSD(
        item,
        hasFreeTrial(item, isGift) ? 0 : item.price * item.quantity - getDiscountedPrice(cart, item).price,
      ),
      unitPriceCents: item.price,
      quantity: item.quantity,
    })),
  );
  // The direct-listed lane: the buyer is charged the listed price as-is, so the summary shows
  // the listed currency rather than dividing that price by our USD exchange rate. Null on every
  // other checkout, which keeps the canonical USD rendering below.
  //
  // Suppressed while the FX-quoted lane is displaying, so that exactly one lane is ever in effect
  // and `localCurrency` below cannot silently prefer one while the tip is computed for the other.
  //
  // Also gated on the same dynamic eligibility PaymentForm uses to mount the element: a discount
  // or surcharge reload can drop the loaded canonical total below Stripe's Payment Element
  // minimum after render, at which point PaymentForm falls back to the CardElement and the charge
  // is canonical USD — so the summary must fall back with it.
  const displayedBuyerCurrency = state.buyerCurrencyRemint
    ? state.buyerCurrencyRemint.previousCurrency
    : state.buyerCurrency;
  const directListedCurrencySelected =
    recurringUpiRegistration ||
    (configuredDirectListedCurrency === null
      ? !(state.paymentMethod === "card" && displayedBuyerCurrency?.toLowerCase() === "usd")
      : selectableDirectListedCurrency !== null && displayedBuyerCurrency?.toLowerCase() !== "usd");
  const listedCurrency =
    buyerCurrencyDisplay || !paySurfaceChargesListedCurrency(state) || !directListedCurrencySelected
      ? null
      : getCheckoutListedCurrencyDisplay(state.checkoutPayment, cart.items, {
          usingSavedCard: displayedUsingSavedCard,
          paymentMethod: state.paymentMethod,
          hasTip: computeTip(state) > 0,
          hasShipping: cart.items.some(itemRequiresShipping),
        });
  // The per-line bases the ORDER submits its tip from: Show.tsx hands computeTipsForLines each
  // line's `getDiscountedPrice(...)`, in the product's own minor units. Passing the same bases to
  // computeTipForListedLines below makes the displayed tip the submitted tip by construction.
  const listedTipLines = cart.items.map((item) => ({
    price: hasFreeTrial(item, isGift) ? 0 : getDiscountedPrice(cart, item).price,
    permalink: item.product.permalink,
  }));
  // When the server sent a listed-currency split for this cart, the sheet and the charge are both
  // built from it, so the summary has to add up the same per-line rounding rather than converting
  // the USD aggregate once.
  const listedAllocations = getMatchingDirectListedAllocations(
    summarySurcharges,
    cart.items.map((item) => item.product.permalink),
  );
  const listedAmounts = getCheckoutListedCurrencyAmounts(listedCurrency, {
    lines: cart.items.map((item) => ({
      priceCents: hasFreeTrial(item, isGift) ? 0 : item.price * item.quantity,
      discountCents: hasFreeTrial(item, isGift) ? 0 : item.price * item.quantity - getDiscountedPrice(cart, item).price,
    })),
    // The tip is canonical USD cents in checkout state on every lane, so it has to be expressed in
    // listed minor units here. Both tip types go through the submission's own allocation rather than
    // a conversion of their own, because any separate arithmetic drifts from what gets charged by a
    // minor unit — see computeTipForListedLines.
    tipCents: computeTipForListedLines(state, listedTipLines),
    usdTaxCents: summarySurcharges?.tax_cents ?? 0,
    usdTaxIncludedCents: summarySurcharges?.tax_included_cents ?? 0,
    usdTaxRemovedCents: summarySurcharges?.tax_removed_cents ?? 0,
    usdShippingCents: summarySurcharges?.shipping_rate_cents ?? 0,
    listedTaxCents: listedAllocations?.reduce((sum, allocation) => sum + allocation.tax_cents, 0),
    listedTaxIncludedCents: listedAllocations?.reduce(
      (sum, allocation) => sum + (allocation.tax_included_cents ?? 0),
      0,
    ),
    listedTaxRemovedCents: listedAllocations?.reduce((sum, allocation) => sum + (allocation.tax_removed_cents ?? 0), 0),
    listedShippingCents: listedAllocations?.reduce((sum, allocation) => sum + allocation.shipping_cents, 0),
  });
  // The one currency the whole summary is formatted in: the FX-quoted buyer currency when a quote
  // is being displayed, else the listed currency on the method-forced lane, else canonical USD
  // (null). At most one of the two lanes is ever active — a quote is only minted for USD-priced
  // carts, and the listed lane only exists for carts priced in a payment method's forced currency.
  const localCurrency: CheckoutLocalCurrencyFormat | null = buyerCurrencyDisplay ?? listedCurrency;
  // Whichever lane's amounts apply, in the shape the summary rows consume. Both lanes produce
  // amounts already in `localCurrency`'s minor units, so rows render them verbatim.
  const localAmounts: {
    linePriceCents: number[];
    discountCents: number;
    tipCents: number;
    taxCents: number;
    taxIncludedCents: number;
    taxRemovedCents: number;
    shippingCents: number;
    subtotalCents: number;
    totalCents: number;
  } | null = presentmentAmounts ?? listedAmounts;

  // The amounts the summary card displays, in the currency it displays them in. Rows backed by a
  // server allocation render that allocation; every other row is converted from canonical USD the
  // same way the formatters below convert it, so the column's one cents decision matches what it
  // prints. Rows that are not rendered are left out, since an off-screen amount must not be able to
  // change what the visible ones look like.
  const toDisplayedCents = (canonicalCents: number) =>
    localCurrency ? toBuyerCurrencyCents(Math.floor(canonicalCents), localCurrency) : Math.floor(canonicalCents);
  const summaryDisplayedCents = [
    ...cart.items.map((item, index) => {
      const allocated = localAmounts?.linePriceCents[index];
      if (allocated != null) return allocated;
      return toDisplayedCents(convertToUSD(item, hasFreeTrial(item, isGift) ? 0 : item.price * item.quantity));
    }),
    // A discounted line prints its post-discount price beside the struck listed one.
    ...cart.items.flatMap((item, index) => {
      if (hasFreeTrial(item, isGift) || getDiscountedPrice(cart, item).price >= item.price * item.quantity) return [];
      const allocated = presentmentAmounts ? buyerCurrencyDisplay?.lineAllocations[index]?.price_cents : undefined;
      return [allocated ?? toDisplayedCents(convertToUSD(item, getDiscountedPrice(cart, item).price))];
    }),
    // A free trial's renewal price prints under its line price in this same column, so it counts
    // toward the column's one cents decision even though it is not charged today.
    ...cart.items
      .filter((item) => hasFreeTrial(item, isGift) && item.recurrence)
      .map((item) => toDisplayedCents(convertToUSD(item, getDiscountedPrice(cart, item).price))),
    localAmounts?.subtotalCents ?? toDisplayedCents(subtotal),
    localAmounts?.taxIncludedCents ?? toDisplayedCents(summarySurcharges?.tax_included_cents ?? 0),
    localAmounts?.taxCents ?? toDisplayedCents(summarySurcharges?.tax_cents ?? 0),
    localAmounts?.taxRemovedCents ?? toDisplayedCents(summarySurcharges?.tax_removed_cents ?? 0),
    localAmounts?.shippingCents ?? toDisplayedCents(summarySurcharges?.shipping_rate_cents ?? 0),
    localAmounts?.discountCents ?? toDisplayedCents(discount),
    localAmounts?.tipCents ?? toDisplayedCents(computeTip(state)),
    localAmounts?.totalCents ?? toDisplayedCents(total ?? 0),
    ...(commissionCompletionTotal > 0 || futureInstallmentsWithoutTipsTotal > 0
      ? [
          buyerCurrencyDisplay?.chargePresentmentTotalCents ?? toDisplayedCents(total == null ? 0 : paymentSplit.today),
          futureInstallmentsPresentmentCents ?? toDisplayedCents(paymentSplit.futureInstallments),
          toDisplayedCents(paymentSplit.completion),
        ]
      : []),
  ];
  // The summary is one column of amounts, so one fractional line switches the whole column to cents;
  // an all-whole cart keeps the compact US$10 look.
  const noCentsIfWhole = summaryAmountsAreAllWhole(summaryDisplayedCents, localCurrency?.subunitToUnit ?? 100);

  // What the pay button restates. Only a plain one-charge cart gets it: commission deposits, installments
  // and pre-order splits charge less than the total today, a test purchase charges nothing, and a cart
  // without a current quote (requoting, a failed requote showing the old one, or a payment setup still
  // refreshing) has no settled amount.
  const hasSplitCharge =
    commissionCompletionTotal > 0 ||
    futureInstallmentsWithoutTipsTotal > 0 ||
    state.products.some((item) => item.isPreorder || item.testPurchase);
  const hasSettledQuote = state.surcharges.type === "loaded" && !state.checkoutPaymentStale;
  const totalText =
    localAmounts && localCurrency
      ? formatPresentmentCents(localAmounts.totalCents, localCurrency, { noCentsIfWhole })
      : formatCheckoutPrice(total ?? 0, localCurrency, { noCentsIfWhole });
  const payRecapAmount =
    total != null && total > 0 && hasSettledQuote && !awaitingBuyerAction && !isRequoting && !hasSplitCharge
      ? totalText
      : null;
  // What each line costs today, after discounts, in the displayed currency. Whether a line is free comes
  // from the cart itself, so it is already current while a requote is in flight.
  const linePrices = cart.items.map((item, index) => {
    const trial = hasFreeTrial(item, isGift);
    const discountedPrice = trial ? 0 : getDiscountedPrice(cart, item).price;
    const allocatedCents = presentmentAmounts ? buyerCurrencyDisplay?.lineAllocations[index]?.price_cents : undefined;
    const localCents = allocatedCents ?? (listedAmounts ? discountedPrice : undefined);
    const canonicalCents = convertToUSD(item, discountedPrice);
    return {
      name: item.product.name,
      isDiscounted: !trial && discountedPrice < item.price * item.quantity,
      isFree: discountedPrice === 0,
      price:
        localCents != null && localCurrency
          ? formatPresentmentCents(localCents, localCurrency, { noCentsIfWhole })
          : formatCheckoutPrice(canonicalCents, localCurrency, { noCentsIfWhole }),
    };
  });
  const subtotalText =
    localAmounts && localCurrency
      ? formatPresentmentCents(localAmounts.subtotalCents, localCurrency, { noCentsIfWhole })
      : formatCheckoutPrice(subtotal, localCurrency, { noCentsIfWhole });
  // A compact summary says no amount twice: the price of an only line is the subtotal, and the total too when nothing
  // comes on top.
  const hasOnlyLine = compact && cart.items.length === 1;
  const repeatsTheLine = (amount: string) => hasOnlyLine && amount === linePrices[0]?.price;
  // A mixed free and paid cart names what is paid for. The line stays put while the cart is requoted so the
  // pay button doesn't jump, but its prices are only shown alongside a settled amount (null means pending),
  // so it never shows a stale price. A failed quote has nothing coming, so the line goes rather than spin.
  // Shipping is listed too, since a free physical item can carry it. The line names what is bought, not a
  // breakdown of the total: tax and tip keep their own rows in the summary just above.
  const showsPaidLines =
    !hasSplitCharge &&
    !awaitingBuyerAction &&
    (state.surcharges.type === "loaded" || quoteInFlight) &&
    linePrices.some((line) => line.isFree) &&
    linePrices.some((line) => !line.isFree);
  const shippingCents = summarySurcharges?.shipping_rate_cents ?? 0;
  const paidLines = showsPaidLines
    ? [
        ...linePrices.filter((line) => !line.isFree).map(({ name, price }) => ({ name, price })),
        ...(shippingCents > 0
          ? [
              {
                name: "Shipping",
                price:
                  localAmounts && localCurrency
                    ? formatPresentmentCents(localAmounts.shippingCents, localCurrency, { noCentsIfWhole })
                    : formatCheckoutPrice(shippingCents, localCurrency, { noCentsIfWhole }),
              },
            ]
          : []),
      ].map((line) => ({ name: line.name, price: payRecapAmount == null ? null : line.price }))
    : [];
  const paidLinesKey = paidLines.map((line) => `${line.name}\u0000${line.price ?? ""}`).join("\u0001");
  // Keyed on the content so the context value only changes when the recap does.
  const payRecap = React.useMemo(
    () => (payRecapAmount == null && paidLines.length === 0 ? null : { amount: payRecapAmount, paidLines }),
    [payRecapAmount, paidLinesKey],
  );

  // Recommendations arrive after the page renders. They sit after the payment form in the
  // single-column (phone) order, so their arrival cannot push the form down. On wide screens the
  // form spans both grid rows and they sit under the cart.
  const recommendations =
    recommendedProducts && recommendedProducts.length > 0 ? (
      <section
        className={classNames(
          "flex flex-col gap-4 @[64rem]:col-start-1 @[64rem]:-mt-2",
          recommendationsAbovePaymentForm && "order-2 @[64rem]:order-none",
        )}
      >
        <h2>
          {recommendedProductsHeading(recommendedProducts, cart.items.length === 1 ? "this item" : "these items")}
        </h2>
        <ProductCardGrid narrow>
          {recommendedProducts.map((product, idx) => (
            // All of this grid is off-screen. so we just eager load the first image
            <Card key={product.id} product={product} eager={idx === 0} />
          ))}
        </ProductCardGrid>
      </section>
    ) : null;
  const recommendationsPlaceholder =
    recommendationsAbovePaymentForm && recommendedProducts == null ? (
      <div className="order-2 min-h-96 @[64rem]:hidden" aria-hidden data-testid="recommendations-placeholder" />
    ) : null;

  // Seats are given to people in the seller's own app, which a frame belongs to.
  const canGiveAsGift = !(embedded && cart.items.some((item) => item.product.is_multiseat_license));
  const giftForm =
    canGiveAsGift &&
    state.products.length === 1 &&
    state.products[0]?.canGift &&
    !state.products[0]?.payInInstallments ? (
      <div className="border-t border-border p-4">
        <GiftForm isMembership={state.products[0].nativeType === "membership"} />
      </div>
    ) : null;
  // Without its only line a checkout in a frame has nothing to show and no way to another product.
  const canRemoveItems = !embedded || cart.items.length > 1;
  // A sold-out line has quantity 0: a price of 0 and a button that buys nothing.
  const soldOut =
    embedded &&
    cart.items.every(
      (item) => item.quantity === 0 && item.product.options.every((option) => option.quantity_left === 0),
    );
  const restart =
    !isGift &&
    cart.items.find(
      (item) =>
        !item.force_new_subscription &&
        item.product.restart_url &&
        !(item.product.restarts_lapsed_membership && item.restart_intent),
    );
  if (restart && restart.product.restart_url) {
    return (
      <div data-slot="checkout-page" className="mx-auto grid w-full max-w-xl gap-4 px-4 py-8 md:py-16">
        <h1>Restart your membership?</h1>
        <CartItemList>
          <div className="grid gap-4 p-4 sm:p-6">
            <h2>{restart.product.name}</h2>
            <p>Review your plan and see what you'll pay today before you restart.</p>
            {cart.items.length > 1 ? (
              <p>To pay for the other items separately, remove this membership from your cart.</p>
            ) : null}
            <NavigationButton color="accent" href={restart.product.restart_url}>
              Review membership
            </NavigationButton>
            {canRemoveItems ? (
              <Button onClick={() => removeCartItem(cart, restart, updateCart)}>Remove from cart</Button>
            ) : null}
          </div>
          {giftForm}
        </CartItemList>
      </div>
    );
  }

  return (
    // data-checkout-scope bounds PaymentForm's scroll-to-first-error scan: wide enough to reach
    // the tip and gift fields above it, narrow enough to ignore the rest of the page.
    <div className="@container mx-auto w-full max-w-400" data-checkout-scope>
      {embedded ? (
        <h1 className="sr-only">Checkout</h1>
      ) : (
        <PageHeader
          className="border-none pb-0 md:px-16 md:pb-0 @[64rem]:mb-2"
          title="Checkout"
          actions={
            // The notice below already links to the seller who sold everything.
            completedPurchase?.store && !cart.items.length ? null : (
              <NavigationButton className="hidden @[64rem]:inline-flex" href={continueShoppingUrl}>
                Continue shopping
              </NavigationButton>
            )
          }
          showTitleOnMobile
        />
      )}
      {/* In flow, not a floating toast: on a narrow viewport a toast sits on top of the heading
          above it, and the buyer loses the page title right when the message needs context. */}
      {soldOutArrival ? (
        <div data-slot="checkout-page" className={classNames("px-4 pt-4", !compact && "md:px-16 md:pt-8")}>
          <Alert variant="danger">
            {soldOutArrival.message}{" "}
            <a href={soldOutArrival.url} className="underline">
              View the product
            </a>
          </Alert>
        </div>
      ) : null}
      {ownedNames.length > 0 ? (
        <div data-slot="checkout-page" className={classNames("px-4 pt-4", !compact && "md:px-16 md:pt-8")}>
          <Alert variant="warning">
            You already own {joinNames(ownedNames)}.{secondChargeNotice}
            {canRemoveItems
              ? ` Remove ${ownedNames.length > 1 ? "them" : "it"} from your cart if you don't want to buy again.`
              : null}
          </Alert>
        </div>
      ) : null}
      {isOpenTuple(cart.items, 1) && !soldOut ? (
        <div data-slot="checkout-page" className={classNames("grid gap-8 p-4", !compact && "md:p-8 md:px-16")}>
          <div
            className={classNames(
              "grid grid-cols-1 items-start",
              compact
                ? "gap-[var(--gridRowSpacing,1rem)]"
                : "gap-x-16 gap-y-8 @[64rem]:grid-cols-[2fr_minmax(26rem,1fr)]",
              // A flexible second row takes whatever height the spanning form needs beyond the cart,
              // so the cart row stays its own height and recommendations start right below it.
              recommendations && "@[64rem]:grid-rows-[auto_1fr]",
            )}
          >
            <div
              className={classNames(
                "grid",
                compact ? "gap-3" : "gap-6",
                recommendationsAbovePaymentForm && "order-1 @[64rem]:order-none",
              )}
            >
              <CartItemList>
                {cart.items.map((item, index) => (
                  <CartItemComponent
                    key={`${item.product.permalink}${item.option_id ? `_${item.option_id}` : ""}`}
                    item={item}
                    cart={cart}
                    alreadyOwned={ownedLines.find((line) => line.item === item) ?? null}
                    isGift={isGift}
                    buyerCurrencyDisplay={localCurrency}
                    presentmentPriceCents={localAmounts?.linePriceCents[index] ?? null}
                    discountedPrice={linePrices[index]?.isDiscounted ? linePrices[index].price : null}
                    noCentsIfWhole={noCentsIfWhole}
                    updateCart={updateCart}
                    canRemove={canRemoveItems}
                  />
                ))}
                {giftForm}
              </CartItemList>
              <CartItemList>
                {displayTipSelector ? (
                  <div className="p-4 sm:p-5">
                    <TipSelector
                      buyerCurrencyDisplay={localCurrency}
                      presentmentTipCents={localAmounts?.tipCents ?? null}
                      isListedCurrency={listedCurrency != null}
                      noCentsIfWhole={noCentsIfWhole}
                      isRequoting={isRequoting}
                    />
                  </div>
                ) : null}
                <div
                  className={classNames(
                    "grid gap-4 p-4 sm:px-5",
                    displayTipSelector && "border-t border-border",
                    compact && "gap-1.5 empty:hidden",
                  )}
                  data-checkout-price-rows="true"
                  aria-busy={isRequoting || awaitingFirstQuote}
                >
                  {state.surcharges.type === "shipping-unavailable" ? (
                    <p role="alert" className="text-sm sm:text-base">
                      {state.surcharges.message}
                    </p>
                  ) : awaitingBuyerAction ? (
                    <p className="text-sm sm:text-base">
                      {unshippableProductCount > 0
                        ? `Remove ${unshippableProductCount === 1 ? "the item" : "the items"} that can't be shipped to see your total.`
                        : "Choose a delivery country to see shipping and your total."}
                    </p>
                  ) : summarySurcharges ? (
                    <>
                      {(compact && subtotal === total) || repeatsTheLine(subtotalText) ? null : (
                        <CartPriceItem title="Subtotal" price={subtotalText} isRequoting={isRequoting} />
                      )}
                      {summarySurcharges.tax_included_cents ? (
                        <CartPriceItem
                          title={`${nameOfSalesTaxForCountry(state.country)} (included)`}
                          price={
                            localAmounts && localCurrency
                              ? formatPresentmentCents(localAmounts.taxIncludedCents, localCurrency, {
                                  noCentsIfWhole,
                                })
                              : formatCheckoutPrice(summarySurcharges.tax_included_cents, localCurrency, {
                                  noCentsIfWhole,
                                })
                          }
                          isRequoting={isRequoting}
                        />
                      ) : null}
                      {summarySurcharges.tax_cents ? (
                        <CartPriceItem
                          title={
                            summarySurcharges.tax_included_cents
                              ? `${nameOfSalesTaxForCountry(state.country)} (added)`
                              : nameOfSalesTaxForCountry(state.country)
                          }
                          price={
                            localAmounts && localCurrency
                              ? formatPresentmentCents(localAmounts.taxCents, localCurrency, { noCentsIfWhole })
                              : formatCheckoutPrice(summarySurcharges.tax_cents, localCurrency, { noCentsIfWhole })
                          }
                          isRequoting={isRequoting}
                        />
                      ) : null}
                      {summarySurcharges.tax_removed_cents ? (
                        <CartPriceItem
                          title={`${nameOfSalesTaxForCountry(state.country)} removed`}
                          price={
                            localAmounts && localCurrency
                              ? formatPresentmentCents(-localAmounts.taxRemovedCents, localCurrency, { noCentsIfWhole })
                              : formatCheckoutPrice(-summarySurcharges.tax_removed_cents, localCurrency, {
                                  noCentsIfWhole,
                                })
                          }
                          isRequoting={isRequoting}
                        />
                      ) : null}
                      {summarySurcharges.shipping_rate_cents ? (
                        <CartPriceItem
                          title="Shipping rate"
                          price={
                            localAmounts && localCurrency
                              ? formatPresentmentCents(localAmounts.shippingCents, localCurrency, { noCentsIfWhole })
                              : formatCheckoutPrice(summarySurcharges.shipping_rate_cents, localCurrency, {
                                  noCentsIfWhole,
                                })
                          }
                          isRequoting={isRequoting}
                        />
                      ) : null}
                    </>
                  ) : awaitingFirstQuote && !compact ? (
                    <CartPriceItem title="Subtotal" price={null} isRequoting />
                  ) : null}
                  {visibleDiscounts.length || discount > 0 ? (
                    <div
                      className={classNames(
                        "grid grid-flow-col justify-between gap-4",
                        compact && "items-baseline text-sm text-muted",
                      )}
                    >
                      <h4 className={classNames("inline-flex flex-wrap items-center gap-2", compact && "text-sm")}>
                        Discounts
                        {cart.items.some((item) => !!item.product.ppp_details && item.price !== 0) &&
                        !cart.rejectPppDiscount ? (
                          <WithTooltip
                            tip="This discount is applied based on the cost of living in your country."
                            position="top"
                          >
                            <Pill asChild size="small" className="font-inherit cursor-pointer items-center">
                              <button
                                onClick={() => updateCart({ rejectPppDiscount: true })}
                                aria-label="Purchasing power parity discount"
                              >
                                Purchasing power parity discount
                                <X className="ml-2 size-5" />
                              </button>
                            </Pill>
                          </WithTooltip>
                        ) : null}
                        {visibleDiscounts.map((code) =>
                          code.automatic ? (
                            <Pill size="small" key={code.code} aria-label="Discount code">
                              {code.code}
                            </Pill>
                          ) : (
                            <Pill
                              size="small"
                              className="cursor-pointer items-center"
                              onClick={() =>
                                updateCart({ discountCodes: cart.discountCodes.filter((item) => item !== code) })
                              }
                              key={code.code}
                              aria-label="Discount code"
                            >
                              {code.code}
                              <X className="ml-2 size-5" />
                            </Pill>
                          ),
                        )}
                      </h4>
                      {discount > 0 ? (
                        <div>
                          {isRequoting ? (
                            <PendingAmount />
                          ) : localAmounts && localCurrency ? (
                            formatPresentmentCents(-localAmounts.discountCents, localCurrency, { noCentsIfWhole })
                          ) : (
                            formatCheckoutPrice(-discount, localCurrency, { noCentsIfWhole })
                          )}
                        </div>
                      ) : null}
                    </div>
                  ) : null}
                  {/* The discount is shown before the server knows who the buyer is, so say who it is for. */}
                  {visibleDiscounts
                    .filter((code) => Object.values(code.products).some((discount) => discount.new_customers_only))
                    .map((code) => (
                      <p key={code.code}>
                        {code.code.toUpperCase()} is for new customers of this store. We check previous purchases when
                        you pay.
                      </p>
                    ))}
                  {cart.items.some((item) => item.product.has_offer_codes) ? (
                    <form
                      className="flex! gap-2"
                      onSubmit={(e) => {
                        e.preventDefault();
                        void applyDiscounts([newDiscountCode]);
                      }}
                    >
                      <Input
                        placeholder="Discount code"
                        value={newDiscountCode}
                        className="flex-1"
                        disabled={discountInputDisabled}
                        onChange={(e) => setNewDiscountCode(e.target.value)}
                      />
                      <Button type="submit" disabled={discountInputDisabled}>
                        Apply
                      </Button>
                    </form>
                  ) : null}
                </div>
                {awaitingBuyerAction ? null : total != null ? (
                  <>
                    {subtotal === total && repeatsTheLine(totalText) ? null : (
                      <footer className="grid gap-4 border-t border-border p-4 sm:px-5" aria-busy={isRequoting}>
                        <CartPriceItem title="Total" price={totalText} variant="large" isRequoting={isRequoting} />
                      </footer>
                    )}
                    <CurrencyPicker
                      configuredDirectListedCurrency={configuredDirectListedCurrency}
                      selectableDirectListedCurrency={selectableDirectListedCurrency}
                      isListedCurrency={listedCurrency != null}
                      surcharges={summarySurcharges}
                      isRequoting={isRequoting}
                    />
                    <CurrencyRefusalNotice summaryCurrencyCode={localCurrency?.currencyCode ?? "usd"} />
                    {commissionCompletionTotal > 0 || futureInstallmentsWithoutTipsTotal > 0 ? (
                      <div
                        className={classNames("grid gap-4 border-t border-border p-4 sm:px-5", compact && "gap-1.5")}
                      >
                        <CartPriceItem
                          title="Payment today"
                          price={
                            buyerCurrencyDisplay
                              ? formatPresentmentCents(
                                  buyerCurrencyDisplay.chargePresentmentTotalCents,
                                  buyerCurrencyDisplay,
                                  { noCentsIfWhole },
                                )
                              : formatCheckoutPrice(paymentSplit.today, localCurrency, { noCentsIfWhole })
                          }
                          isRequoting={isRequoting}
                        />
                        {commissionCompletionTotal > 0 ? (
                          <CartPriceItem
                            title="Payment after completion"
                            price={formatCheckoutPrice(paymentSplit.completion, localCurrency, { noCentsIfWhole })}
                            isRequoting={isRequoting}
                          />
                        ) : null}
                        {futureInstallmentsWithoutTipsTotal > 0 ? (
                          <CartPriceItem
                            title="Future installments"
                            price={
                              buyerCurrencyDisplay && futureInstallmentsPresentmentCents != null
                                ? formatPresentmentCents(futureInstallmentsPresentmentCents, buyerCurrencyDisplay, {
                                    noCentsIfWhole,
                                  })
                                : formatCheckoutPrice(paymentSplit.futureInstallments, localCurrency, {
                                    noCentsIfWhole,
                                  })
                            }
                            isRequoting={isRequoting}
                          />
                        ) : null}
                      </div>
                    ) : null}
                  </>
                ) : awaitingFirstQuote && !hasOnlyLine ? (
                  <footer className="grid gap-4 border-t border-border p-4 sm:px-5" aria-busy>
                    <CartPriceItem title="Total" price={null} variant="large" isRequoting />
                  </footer>
                ) : null}
              </CartItemList>
            </div>
            <PayRecapContext.Provider value={payRecap}>
              <PaymentForm
                shareUrl={shareUrl}
                refusal={refusal}
                className={classNames(
                  recommendations && "@[64rem]:row-span-2",
                  recommendationsAbovePaymentForm && "order-3 @[64rem]:order-none",
                )}
              />
            </PayRecapContext.Provider>
            {embedded ? null : (
              <NavigationButton
                className={classNames("@[64rem]:hidden", recommendationsAbovePaymentForm && "order-4")}
                href={continueShoppingUrl}
              >
                Continue shopping
              </NavigationButton>
            )}
            {recommendations}
            {recommendationsPlaceholder}
          </div>
        </div>
      ) : embedded ? (
        soldOutArrival ? null : (
          <p data-slot="checkout-page" className="p-4 text-center md:p-8">
            This product isn't available right now.
          </p>
        )
      ) : (
        <div className="p-4 md:p-8">
          {completedPurchase ? (
            <div className="grid gap-4">
              <CompletedPurchaseNotice purchase={completedPurchase} />
              {completedPurchase.store ? null : (
                <NavigationButton className="mx-auto w-full max-w-2xl @[64rem]:hidden" href={continueShoppingUrl}>
                  Continue shopping
                </NavigationButton>
              )}
            </div>
          ) : (
            <Placeholder>
              {emptiedStore ? (
                <>
                  <Avatar src={emptiedStore.avatar_url} alt="" className="w-16" />
                  <h3 className="max-w-full wrap-anywhere">{emptiedStore.name}</h3>
                  <p>Your cart is empty.</p>
                  <Button asChild color="accent">
                    <a href={emptiedStore.profile_url}>Visit store</a>
                  </Button>
                </>
              ) : (
                <>
                  <PlaceholderImage src={placeholder} />
                  <h3>You haven't added anything...yet!</h3>
                  <p>Once you do, it'll show up here so you can complete your purchases.</p>
                  <Button asChild color="accent">
                    <a href={discoverUrl}>Discover products</a>
                  </Button>
                </>
              )}
              {cart.returnUrl ? (
                <NavigationButton className="@[64rem]:hidden" href={cart.returnUrl}>
                  Continue shopping
                </NavigationButton>
              ) : null}
            </Placeholder>
          )}
        </div>
      )}
    </div>
  );
};

const TipSelector = ({
  buyerCurrencyDisplay,
  presentmentTipCents,
  isListedCurrency = false,
  noCentsIfWhole = true,
  isRequoting = false,
}: {
  buyerCurrencyDisplay?: CheckoutLocalCurrencyFormat | null;
  presentmentTipCents?: number | null;
  // True while checkout displays the listed-currency lane. The listed lane preserves fixed tips
  // exactly as typed instead of round-tripping them through canonical USD cents.
  isListedCurrency?: boolean;
  noCentsIfWhole?: boolean;
  isRequoting?: boolean;
}) => {
  const [state, dispatch] = useState();
  const errors = getErrors(state);
  const tipError = useFieldError("tip", "Enter a tip amount.");
  const showPercentageOptions = getTotalPriceFromProducts(state) > 0;

  React.useEffect(() => {
    if (!showPercentageOptions && state.tip.type === "percentage")
      dispatch({ type: "set-value", tip: { type: "fixed", amount: 0 } });
  }, [showPercentageOptions]);

  const tipPercentages = [0, 15, 20, 25];
  // The tip is canonical USD cents in state on every lane, so a tip typed into the box has to be
  // converted back into whichever currency the summary displays before it can be shown again.
  //
  // Show the SAME figure the row below and the charge use (`presentmentTipCents`, which comes from
  // the submission's own per-line allocation) rather than converting the stored canonical cents at
  // the exchange rate. The two disagree: on a R$49.90 product whose canonical price rounded to 915
  // cents, the allocation divides by 4990/915 while the stored rate is 5.45, so typing R$10.00
  // stores 183 canonical cents and the rate conversion renders R$9.97 in the box while the summary
  // and the charge are R$9.98. Two different amounts on one screen is exactly what this lane
  // exists to remove, and the box is the number the buyer typed into, so it must be the charged one.
  const fixedTipCents =
    state.tip.type !== "fixed" || state.tip.amount == null
      ? null
      : buyerCurrencyDisplay &&
          state.tip.presentmentAmount != null &&
          state.tip.presentmentCurrency?.toLowerCase() === buyerCurrencyDisplay.currencyCode.toLowerCase()
        ? state.tip.presentmentAmount
        : buyerCurrencyDisplay && presentmentTipCents != null
          ? presentmentTipCents
          : buyerCurrencyDisplay
            ? toBuyerCurrencyCents(state.tip.amount, buyerCurrencyDisplay)
            : state.tip.amount;

  return (
    <div className="@container flex flex-col gap-2 sm:gap-3">
      <CartPriceItem
        title="Add a tip?"
        price={
          presentmentTipCents != null && buyerCurrencyDisplay
            ? formatPresentmentCents(presentmentTipCents, buyerCurrencyDisplay, { noCentsIfWhole })
            : formatCheckoutPrice(computeTip(state), buyerCurrencyDisplay, { noCentsIfWhole })
        }
        variant="tip"
        isRequoting={isRequoting}
      />
      <div className="grid grid-cols-1 gap-4 @[52rem]:grid-cols-5">
        {showPercentageOptions ? (
          <Tabs
            variant="buttons"
            role="radiogroup"
            aria-label="Tip percentage"
            className="col-span-full grid-cols-1! @3xs:grid-cols-2! @sm:grid-cols-4! @[52rem]:col-span-4!"
          >
            {tipPercentages.map((percentage) => (
              <Tab
                key={percentage}
                isSelected={state.tip.type === "percentage" && percentage === state.tip.percentage}
                asChild
              >
                <Button
                  className="justify-center! whitespace-nowrap"
                  role="radio"
                  aria-checked={state.tip.type === "percentage" && percentage === state.tip.percentage}
                  onClick={() => {
                    dispatch({
                      type: "set-value",
                      tip: {
                        type: "percentage",
                        percentage,
                      },
                    });
                  }}
                  disabled={isProcessing(state)}
                >
                  {percentage === 0 ? "No Tip" : `${percentage}%`}
                </Button>
              </Tab>
            ))}
          </Tabs>
        ) : null}
        <Fieldset state={errors.has("tip") ? "danger" : undefined} className="col-span-full @[52rem]:col-span-1!">
          <PriceInput
            hasError={errors.has("tip")}
            ariaLabel="Tip"
            ariaDescribedBy={tipError.describedBy}
            currencyCode={buyerCurrencyDisplay?.currencyCode ?? "usd"}
            cents={fixedTipCents}
            onChange={(newAmount) => {
              dispatch({
                type: "set-value",
                tip: {
                  type: "fixed",
                  amount:
                    buyerCurrencyDisplay && newAmount != null
                      ? toCanonicalCents(newAmount, buyerCurrencyDisplay)
                      : newAmount,
                  // Keep the amount exactly as typed, in the currency it was typed in, so the
                  // method-forced lane can bill that figure rather than a canonical rounding of
                  // it. `amount` above stays the canonical USD source of truth every other
                  // consumer reads; this is only consulted on that one lane.
                  listedAmount: isListedCurrency ? newAmount : null,
                  presentmentAmount: buyerCurrencyDisplay ? newAmount : null,
                  presentmentCurrency: buyerCurrencyDisplay?.currencyCode ?? null,
                },
              });
            }}
            placeholder="Custom tip"
            disabled={isProcessing(state)}
            name="tip_amount"
          />
          {tipError.message}
        </Fieldset>
      </div>
    </div>
  );
};

// A summary amount while its re-quote is in flight. The figure still on screen belongs to the
// currency the buyer just left, and a dimmed wrong-currency number reads as the new price, so the
// amount is replaced rather than faded. Sized like a typical amount so the row does not jump when
// the real one lands.
const PendingAmount = () => <Skeleton className="h-5 w-16" aria-hidden="true" />;

const compactAmountClasses = "text-base leading-snug font-semibold text-foreground sm:text-base";

const CartPriceItem = ({
  title,
  price,
  variant = "default",
  isRequoting = false,
}: {
  title: React.ReactNode;
  price: string | number | null;
  variant?: "default" | "large" | "tip";
  isRequoting?: boolean;
}) => {
  const compact = useCheckoutAppearance()?.compact ?? false;
  const isLarge = variant === "large";
  const isDefault = variant === "default";
  const compactClasses = compact && (isLarge ? compactAmountClasses : "text-sm text-muted sm:text-sm");

  return (
    <div className={classNames("grid grid-flow-col justify-between gap-4")}>
      <h4
        className={classNames(
          "inline-flex flex-wrap gap-2",
          isLarge ? "text-base font-bold sm:text-xl" : "text-sm sm:text-base",
          compactClasses,
        )}
      >
        {title}
      </h4>
      <div className={classNames("text-base sm:text-lg", !isDefault && "font-bold", compactClasses)}>
        {isRequoting ? <PendingAmount /> : price}
      </div>
    </div>
  );
};

const cartActionButtonClasses = "h-8 w-15 !p-0 !text-xs";

const CartItemComponent = ({
  item,
  cart,
  alreadyOwned = null,
  updateCart,
  isGift,
  buyerCurrencyDisplay,
  presentmentPriceCents,
  discountedPrice = null,
  noCentsIfWhole,
  canRemove,
}: {
  item: CartItemProps;
  cart: CartState;
  alreadyOwned?: { charged: boolean } | null;
  updateCart: (update: Partial<CartState>) => void;
  isGift: boolean;
  buyerCurrencyDisplay?: CheckoutLocalCurrencyFormat | null;
  // This line's share of the locked buyer-currency total, allocated by the server. When
  // present it is displayed verbatim so the line matches both the checkout total and the
  // amount later persisted for the receipt; converting the USD price here instead can be a
  // cent off from both.
  presentmentPriceCents?: number | null;
  // The line's price after discounts, already formatted in the displayed currency; null when no discount applies.
  discountedPrice?: string | null;
  noCentsIfWhole: boolean;
  canRemove: boolean;
}) => {
  const compact = useCheckoutAppearance()?.compact ?? false;
  const [editPopoverOpen, setEditPopoverOpen] = React.useState(false);
  const [selection, setSelection] = React.useState<PriceSelection>({
    rent: item.rent,
    optionId: item.option_id,
    price: { value: item.price, error: false },
    quantity: item.quantity,
    recurrence: item.recurrence,
    callStartTime: item.call_start_time,
    payInInstallments: item.pay_in_installments,
    renewsAfterDuration: item.renews_after_duration,
  });
  const [error, setError] = React.useState<null | string>(null);

  const discountForSelection = (candidateSelection: PriceSelection) => {
    const selectionWithoutDiscount = applySelection(item.product, null, candidateSelection);
    const provisionalItem = {
      ...item,
      price: selectionWithoutDiscount.isPWYW
        ? (candidateSelection.price.value ?? selectionWithoutDiscount.priceCents)
        : selectionWithoutDiscount.priceCents,
      quantity: candidateSelection.quantity,
      option_id: candidateSelection.optionId,
      recurrence: candidateSelection.recurrence,
      rent: candidateSelection.rent,
      call_start_time: candidateSelection.callStartTime,
      pay_in_installments: candidateSelection.payInInstallments,
      renews_after_duration: !!candidateSelection.renewsAfterDuration,
    };
    const provisionalCart = {
      ...cart,
      items: cart.items.map((candidate) => (candidate === item ? provisionalItem : candidate)),
    };
    return getDiscountedPrice(provisionalCart, provisionalItem);
  };
  const discount = discountForSelection(selection);

  const { priceCents, isPWYW } = applySelection(
    item.product,
    discount.discount && discount.discount.type !== "ppp" ? discount.discount.value : null,
    selection,
    // Checkout has already checked discount eligibility across the cart.
    { preserveOncePerCartAllocation: true, discountConditionsVerified: true },
  );

  const saveChanges = () => {
    if (isPWYW && (selection.price.value === null || selection.price.value < priceCents))
      return setSelection({ ...selection, price: { ...selection.price, error: true } });
    if (selection.optionId !== item.option_id && findCartItem(cart, item.product.permalink, selection.optionId))
      return setError("You already have this item in your cart.");
    const index = cart.items.findIndex((i) => i === item);
    const items = cart.items.slice();
    items[index] = {
      ...item,
      price: isPWYW ? (selection.price.value ?? priceCents) : priceCents,
      option_id: selection.optionId,
      recurrence: selection.recurrence,
      rent: selection.rent,
      quantity: selection.quantity,
      call_start_time: selection.callStartTime,
      pay_in_installments: selection.payInInstallments,
      renews_after_duration: !!selection.renewsAfterDuration,
    };
    updateCart({ items });
    setEditPopoverOpen(false);
  };

  const option = item.product.options.find((option) => option.id === item.option_id);
  const freeTrial = !!hasFreeTrial(item, isGift);
  const price = freeTrial ? 0 : item.price * item.quantity;
  const listedPrice =
    presentmentPriceCents != null && buyerCurrencyDisplay
      ? formatPresentmentCents(presentmentPriceCents, buyerCurrencyDisplay, { noCentsIfWhole })
      : formatCheckoutPrice(convertToUSD(item, price), buyerCurrencyDisplay, { noCentsIfWhole });
  const { discount: appliedDiscount, price: firstPayment } = getDiscountedPrice(cart, item);
  // A free first payment saves no card, so it promises no renewal price.
  const discountEndsAfterFirstPayment =
    discountedPrice != null &&
    firstPayment > 0 &&
    !!appliedDiscount &&
    appliedDiscount.type !== "ppp" &&
    appliedDiscount.value.duration_in_billing_cycles === 1;
  // Rendered below the row, across the whole line: the details column is too
  // narrow for it at phone widths.
  const durationInMonths = durationForSelection(item.product, item.renews_after_duration);
  const renewalNotice =
    item.recurrence && !isGift && !isSingleChargeDuration(item.recurrence, durationInMonths)
      ? renewalReminderNotice(item.product.recurrences, item.recurrence, { freeTrial })
      : null;
  const bundleContents =
    item.product.bundle_products.length > 0 ? (
      <div className="flex flex-col gap-3">
        <h4>This bundle contains...</h4>
        <CartItemList className="overflow-hidden">
          {item.product.bundle_products.map((bundleProduct) => (
            <CartItem key={bundleProduct.product_id} isBundleItem>
              <CartItemMedia className={compact ? "h-10 w-10 self-center" : "h-20 w-20"}>
                <a href={bundleProduct.url}>
                  <Thumbnail url={bundleProduct.thumbnail_url} nativeType={bundleProduct.native_type} />
                </a>
              </CartItemMedia>
              <span className="sr-only">Qty: {bundleProduct.quantity || item.quantity}</span>
              <CartItemMain className={compact ? "gap-0.5 p-0 pl-3" : "h-20"}>
                <CartItemTitle className={classNames("line-clamp-1", compact && "leading-snug sm:text-base")}>
                  {bundleProduct.name}
                </CartItemTitle>
                {bundleProduct.variant ? (
                  <CartItemFooter className="line-clamp-1">
                    <span>
                      <strong>{variantLabel(bundleProduct.native_type)}:</strong> {bundleProduct.variant.name}
                    </span>
                  </CartItemFooter>
                ) : null}
              </CartItemMain>
            </CartItem>
          ))}
        </CartItemList>
      </div>
    ) : null;

  const noticeClasses = classNames("text-sm", compact && "text-muted");
  const priceClasses = classNames(
    "current-price text-base font-bold whitespace-nowrap sm:text-lg",
    compact && compactAmountClasses,
  );

  return (
    <CartItem
      // Below sm the price moves to its own line when it would leave the name less than its min-w-24.
      className="max-sm:[&>section:first-child]:flex-wrap"
      extra={
        alreadyOwned || renewalNotice || bundleContents ? (
          <>
            {alreadyOwned ? (
              <span className={noticeClasses}>
                {alreadyOwned.charged
                  ? "You already own this. Checking out charges you again."
                  : "You already own this."}
              </span>
            ) : null}
            {renewalNotice ? <span className={noticeClasses}>{renewalNotice}</span> : null}
            {bundleContents}
          </>
        ) : null
      }
    >
      {compact ? null : (
        // shrink-0 goes on this wrapper, the row's flex item: a shrunk wrapper crops the thumbnail.
        <div className="relative inline-flex shrink-0">
          <CartItemMedia className="h-16 w-16 sm:h-30 sm:w-30">
            <a href={item.product.url}>
              <Thumbnail url={item.product.thumbnail_url} nativeType={item.product.native_type} />
            </a>
          </CartItemMedia>
          <CartItemQuantity>{item.quantity}</CartItemQuantity>
        </div>
      )}

      {/* From sm up, min-w-33 = two cartActionButtonClasses widths (w-15) plus the gap-3 between
          them. Without it, a wide CartItemEnd (long price strings on free-trial
          memberships) squeezes this zero-basis column until the buttons stack. */}
      <CartItemMain className={classNames("min-w-24 sm:min-w-33", compact && "gap-0.5")}>
        <CartItemTitle className={classNames(compact && "leading-snug font-semibold sm:text-base")}>
          {/* dir="auto" lets RTL product names render right-to-left (gumroad-private#1259). */}
          {compact ? (
            <span dir="auto">{item.product.name}</span>
          ) : (
            <a href={item.product.url} className="no-underline" dir="auto">
              {item.product.name}
            </a>
          )}
        </CartItemTitle>
        {compact ? null : (
          <a href={item.product.creator.profile_url} className="line-clamp-2 text-sm">
            {item.product.creator.name}
          </a>
        )}
        <CartItemFooter className={classNames(compact && "text-muted")}>
          {compact ? (
            option?.name ? (
              <span>
                {item.quantity > 1 ? `${item.quantity} × ` : null}
                {option.name}
              </span>
            ) : item.quantity > 1 ? (
              <span>Qty: {item.quantity}</span>
            ) : null
          ) : option?.name ? (
            <span>
              <strong>{variantLabel(item.product.native_type)}:</strong> {option.name}
            </span>
          ) : null}
          {item.product.membership_length_choice && !isGift ? (
            <span>
              <strong>Length:</strong>{" "}
              {durationInMonths ? `Ends after ${formatDurationInMonths(durationInMonths)}` : "Renews automatically"}
            </span>
          ) : null}
          {item.call_start_time ? (
            <span>
              <strong>Time:</strong> {formatCallDate(new Date(item.call_start_time), { date: { hideYear: true } })}
            </span>
          ) : null}
          <CartItemActions className={classNames(compact && "empty:hidden")}>
            {!compact &&
            ((item.product.rental && !item.product.rental.rent_only) ||
              item.product.is_quantity_enabled ||
              item.product.is_multiseat_license ||
              item.product.recurrences ||
              item.product.options.length > 0 ||
              item.product.installment_plan ||
              isPWYW) ? (
              <Popover open={editPopoverOpen} onOpenChange={setEditPopoverOpen}>
                <PopoverAnchor>
                  {/* PopoverTrigger merges all-unset into the button, which drops box-sizing to content-box. */}
                  <PopoverTrigger asChild>
                    <Button className={classNames("box-border", cartActionButtonClasses)}>Edit</Button>
                  </PopoverTrigger>
                </PopoverAnchor>
                <PopoverContent className="max-h-[var(--radix-popover-content-available-height,80vh)] overflow-auto">
                  <div className="flex w-96 flex-col gap-4">
                    <ConfigurationSelector
                      selection={selection}
                      setSelection={(selection) => {
                        setError(null);
                        setSelection(selection);
                      }}
                      product={item.product}
                      isGift={isGift}
                      discount={discount.discount && discount.discount.type !== "ppp" ? discount.discount.value : null}
                      discountForSelection={(candidateSelection) => {
                        const candidateDiscount = discountForSelection(candidateSelection).discount;
                        return candidateDiscount && candidateDiscount.type !== "ppp" ? candidateDiscount.value : null;
                      }}
                      showInstallmentPlan
                    />
                    {error ? <Alert variant="danger">{error}</Alert> : null}
                    <Button color="accent" onClick={saveChanges}>
                      Save changes
                    </Button>
                  </div>
                </PopoverContent>
              </Popover>
            ) : null}
            {canRemove ? (
              <Button className={cartActionButtonClasses} onClick={() => removeCartItem(cart, item, updateCart)}>
                Remove
              </Button>
            ) : null}
          </CartItemActions>
        </CartItemFooter>
      </CartItemMain>
      {/* From sm up, cap this column at half the row so a long price string (e.g.
          "US$99.99 monthly after" on a free-trial membership) wraps onto a
          second line instead of squeezing the title column. */}
      <CartItemEnd className={classNames("text-right sm:max-w-1/2", compact && "gap-0.5 text-muted")}>
        {discountedPrice != null ? (
          // Wraps the struck price under the discounted one when the half-width column is too narrow.
          <span className="flex flex-wrap items-baseline justify-end gap-x-2">
            <s className="text-sm font-normal text-muted" aria-label="Original price">
              {listedPrice}
            </s>
            <span className={priceClasses} aria-label="Price">
              {discountedPrice}
            </span>
          </span>
        ) : (
          <span className={priceClasses} aria-label="Price">
            {listedPrice}
          </span>
        )}
        {freeTrial && item.product.free_trial ? (
          <>
            <span className="text-sm">
              {item.product.free_trial.duration.amount === 1
                ? `one ${item.product.free_trial.duration.unit}`
                : `${item.product.free_trial.duration.amount} ${item.product.free_trial.duration.unit}s`}{" "}
              free
            </span>
            {item.recurrence ? (
              <span className="text-sm">
                {/* Free-trial memberships are recurring, which the client-confirm Payment Element
                    (and so the listed-currency lane) never accepts, so this renewal price is
                    always a canonical USD amount. */}
                {formatAmountPerRecurrence(
                  item.recurrence,
                  formatCheckoutPrice(convertToUSD(item, discount.price), buyerCurrencyDisplay, {
                    noCentsIfWhole,
                  }),
                )}{" "}
                after
              </span>
            ) : null}
          </>
        ) : item.pay_in_installments && item.product.installment_plan ? (
          <span className="text-sm">in {item.product.installment_plan.number_of_installments} installments</span>
        ) : item.recurrence ? (
          isGift ? (
            <span className="text-sm">{recurrenceDurationLabels[item.recurrence]}</span>
          ) : isSingleChargeDuration(item.recurrence, durationInMonths) ? (
            // A fixed-length membership whose duration is one recurrence period
            // charges exactly once, so "Yearly" would wrongly suggest renewals.
            <span className="text-sm">One-time payment</span>
          ) : discountEndsAfterFirstPayment ? (
            <>
              <span className="text-sm">First payment</span>
              <span className="text-sm">{formatAmountPerRecurrence(item.recurrence, listedPrice)} after</span>
            </>
          ) : (
            <span className="text-sm">{recurrenceNames[item.recurrence]}</span>
          )
        ) : null}
      </CartItemEnd>
    </CartItem>
  );
};
