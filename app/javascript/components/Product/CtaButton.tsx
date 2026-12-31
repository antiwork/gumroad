import * as React from "react";

import { trackUserProductAction } from "$app/data/user_action_event";
import type { Discount } from "$app/parsers/checkout";
import { CustomButtonTextOption } from "$app/parsers/product";
import { CurrencyCode, getIsSingleUnitCurrency } from "$app/utils/currency";
import { formatInstallmentPaymentSchedule } from "$app/utils/price";
import { assertResponseError } from "$app/utils/request";
import { trackProductEvent } from "$app/utils/user_analytics";

import { NavigationButton } from "$app/components/Button";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { getNotForSaleMessage, Product, ProductDiscount, Purchase } from "$app/components/Product";
import {
  applySelection,
  buyerLocalContextFor,
  hasMetDiscountConditions,
  PriceSelection,
  withConfiguredOncePerCartAmount,
} from "$app/components/Product/ConfigurationSelector";
import { INCOMPLETE_PURCHASE_CTA_LABEL, needsOptionChoice } from "$app/components/Product/purchaseReadiness";
import { useOriginalLocation } from "$app/components/useOriginalLocation";
import { useRunOnce } from "$app/components/useRunOnce";

type Props = {
  product: Product;
  purchase: Purchase | null;
  discountCode: ProductDiscount | null;
  selection: PriceSelection;
  label?: string | undefined;
  showInstallmentPlanNotes?: boolean;
  // The discount for this selection is not quoted yet: there is no checkout link to follow.
  pricePending?: boolean;
  // A quote for it is on its way, as opposed to failed or waiting for the buyer.
  priceLoading?: boolean;
  onClick?: React.MouseEventHandler<HTMLAnchorElement>;
};

export const trackCtaClick = ({
  sellerId,
  permalink,
  name,
  priceCents,
  currencyCode,
}: {
  sellerId: string | undefined;
  permalink: string;
  name: string;
  priceCents?: number;
  currencyCode?: CurrencyCode;
}) => {
  if (sellerId)
    trackProductEvent(sellerId, {
      permalink,
      action: "iwantthis",
      product_name: name,
      ...(priceCents !== undefined && currencyCode
        ? {
            value: priceCents / (getIsSingleUnitCurrency(currencyCode) ? 1 : 100),
            currency: currencyCode.toUpperCase(),
          }
        : {}),
    });
  trackUserProductAction({
    name: "i_want_this",
    permalink,
  }).catch(assertResponseError);
};

// TODO replace this with a free-form input
const ctaNames = {
  i_want_this_prompt: "I want this!",
  buy_this_prompt: "Buy this",
  pay_prompt: "Pay",
  donate_prompt: "Donate",
  support_prompt: "Support",
  tip_prompt: "Tip",
};
export const getCtaName = (cta: CustomButtonTextOption) => ctaNames[cta];

export const getUndiscountedPWYWPrice = (
  discountedPrice: number,
  discount: Discount,
  quantity: number,
  minimumPrices?: { discounted: number; undiscounted: number },
) => {
  const configuredDiscount = withConfiguredOncePerCartAmount(discount);
  if (configuredDiscount.type === "percent") return discountedPrice / ((100 - configuredDiscount.percents) / 100.0);
  if (configuredDiscount.once_per_cart && quantity === 1 && discountedPrice === minimumPrices?.discounted)
    return minimumPrices.undiscounted;
  return !configuredDiscount.once_per_cart || quantity === 1
    ? discountedPrice + configuredDiscount.cents
    : discountedPrice;
};

const PARAMETERS_NOT_INHERITED_FROM_URL = new Set([
  "code",
  "embed",
  "option",
  "pay_in_installments",
  "price",
  "product",
  "quantity",
  "recurrence",
  "referrer",
  "renews_after_duration",
  "rent",
  "target_resource_id",
  "target_resource_type",
  "utm_campaign",
  "utm_content",
  "utm_medium",
  "utm_source",
  "utm_term",
]);

export const CtaButton = React.forwardRef<HTMLAnchorElement, Props>(
  (
    {
      product,
      purchase,
      discountCode,
      selection,
      label,
      onClick,
      showInstallmentPlanNotes = false,
      pricePending = false,
      priceLoading = false,
    },
    ref,
  ) => {
    const compactOnMobile = "max-lg:text-sm max-lg:px-2 max-lg:py-3 whitespace-nowrap shrink-0";
    const { searchParams } = new URL(useOriginalLocation());

    const [referrer, setReferrer] = React.useState("");
    useRunOnce(() => setReferrer(document.referrer));

    const { selectedOption, priceCents, pppDiscounted, discountedPriceCents, discountedTotalCents, maxQuantity } =
      applySelection(product, discountCode?.valid ? discountCode.discount : null, selection);

    const url = new URL(Routes.checkout_url());

    const transformations: Record<string, string> = { a: "affiliate_id" };

    for (const [key, value] of searchParams.entries()) {
      if (PARAMETERS_NOT_INHERITED_FROM_URL.has(key)) continue;
      url.searchParams.set(transformations[key] ?? key, value);
    }

    url.searchParams.set("product", product.permalink);
    if (selection.optionId) url.searchParams.set("option", selection.optionId);
    if (selection.recurrence) url.searchParams.set("recurrence", selection.recurrence);
    if (selection.callStartTime) url.searchParams.set("call_start_time", selection.callStartTime);
    url.searchParams.set("quantity", selection.quantity.toString());
    if (selection.rent) url.searchParams.set("rent", "true");
    if (product.membership_length_choice)
      url.searchParams.set("renews_after_duration", selection.renewsAfterDuration ? "true" : "false");
    let price = selection.price.value ?? product.price_cents + (selectedOption?.price_difference_cents ?? 0);
    if ((product.pwyw || selectedOption?.is_pwyw) && selection.price.value != null) {
      if (pppDiscounted && product.ppp_details) {
        price /= product.ppp_details.factor;
      } else if (
        discountCode?.valid &&
        hasMetDiscountConditions(discountCode.discount, selection.quantity) &&
        Math.max(price, priceCents) * Math.min(selection.quantity, maxQuantity ?? Infinity) >=
          (discountCode.discount.minimum_amount_cents ?? 0)
      ) {
        price = getUndiscountedPWYWPrice(price, discountCode.discount, selection.quantity, {
          discounted: discountedPriceCents,
          undiscounted: priceCents,
        });
      }

      url.searchParams.set("price", Math.round(price).toString());
    }
    if (discountCode?.valid && hasMetDiscountConditions(discountCode.discount, selection.quantity) && !pppDiscounted)
      url.searchParams.set("code", discountCode.code);

    const referrerValue = searchParams.get("referrer") || referrer || null;
    if (referrerValue) url.searchParams.set("referrer", referrerValue);

    if (getNotForSaleMessage(product) || product.sold_with) return null;

    const urlWithInstallments = new URL(url);
    urlWithInstallments.searchParams.set("pay_in_installments", "true");

    const buttonCommonProps = {
      target: "_top",
      disabled: pricePending,
      "aria-busy": priceLoading,
      onClick: (evt: React.MouseEvent<HTMLAnchorElement>) => {
        if (pricePending) {
          evt.preventDefault();
          return;
        }
        onClick?.(evt);
        if (evt.defaultPrevented) return;
        trackCtaClick({
          sellerId: product.seller?.id,
          name: product.name,
          permalink: product.permalink,
          priceCents:
            (product.pwyw || selectedOption?.is_pwyw) && selection.price.value != null
              ? selection.price.value * selection.quantity
              : discountedTotalCents,
          currencyCode: product.currency_code,
        });
      },
      // Resolves a Safari rendering bug that makes the button too tall
      style: { alignItems: "unset" },
    };

    return (
      <>
        <NavigationButton
          ref={ref}
          href={pricePending ? undefined : url.toString()}
          color="accent"
          className={compactOnMobile}
          {...buttonCommonProps}
        >
          {priceLoading ? <LoadingSpinner /> : null}
          {needsOptionChoice(product, selection)
            ? INCOMPLETE_PURCHASE_CTA_LABEL
            : (label ??
              (purchase && (purchase.was_paid || product.recurrences)
                ? "Purchase again"
                : product.recurrences
                  ? "Subscribe"
                  : selection.rent
                    ? "Rent"
                    : product.custom_button_text_option
                      ? getCtaName(product.custom_button_text_option)
                      : "I want this!"))}
        </NavigationButton>

        {product.installment_plan && product.installment_plan.number_of_installments > 1 && discountedPriceCents > 0 ? (
          <>
            <NavigationButton
              color="black"
              href={pricePending ? undefined : urlWithInstallments.toString()}
              className={compactOnMobile}
              {...buttonCommonProps}
            >
              Pay in {product.installment_plan.number_of_installments} installments
            </NavigationButton>
            {showInstallmentPlanNotes ? (
              <small className="block text-center">
                {formatInstallmentPaymentSchedule(
                  discountedPriceCents,
                  buyerLocalContextFor(product),
                  product.installment_plan.number_of_installments,
                )}
              </small>
            ) : null}
          </>
        ) : null}

        {purchase && !purchase.was_paid && !product.recurrences ? (
          <small className="block text-center">You already own this</small>
        ) : null}
      </>
    );
  },
);
CtaButton.displayName = "CtaButton";
