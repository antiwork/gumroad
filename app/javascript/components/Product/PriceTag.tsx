import * as React from "react";

import type { BuyerLocalPricing } from "$app/utils/buyerLocalPricing";
import { classNames } from "$app/utils/classNames";
import {
  CurrencyCode,
  formatBuyerLocalOrSetPrice,
  formatPriceCentsWithoutCurrencySymbolAndComma,
} from "$app/utils/currency";
import { formatRecurrenceWithDuration, RecurrenceId } from "$app/utils/recurringPricing";

type Props = {
  url?: string;
  currencyCode: CurrencyCode;
  price: number;
  oldPrice?: number | undefined;
  // The price before a discount. Not the same as `oldPrice`, which can also be what the products of a bundle cost apart.
  undiscountedPrice?: number | undefined;
  recurrence?:
    | {
        id: RecurrenceId;
        duration_in_months: number | null;
      }
    | undefined;
  isPayWhatYouWant: boolean;
  isSalesLimited: boolean;
  creatorName?: string | undefined;
  buyerCurrency?: string | null | undefined;
  buyerLocalCurrencyRate?: number | null | undefined;
  buyerLocalCurrencySubunitToUnit?: number | null | undefined;
  buyerLocalPriceCents?: number | null | undefined;
  buyerLocalOriginalPriceCents?: number | null | undefined;
  buyerLocalPricing?: BuyerLocalPricing | null | undefined;
};

export const PriceTag = ({
  url,
  currencyCode,
  oldPrice,
  price,
  undiscountedPrice,
  recurrence,
  isPayWhatYouWant,
  isSalesLimited,
  creatorName,
  buyerCurrency,
  buyerLocalCurrencyRate,
  buyerLocalCurrencySubunitToUnit,
  buyerLocalPriceCents,
  buyerLocalOriginalPriceCents,
  buyerLocalPricing,
}: Props) => {
  const buyerLocalContext = {
    currencyCode,
    buyerCurrency,
    buyerLocalCurrencyRate,
    buyerLocalCurrencySubunitToUnit,
    buyerLocalPricing,
  };
  const formatDisplayPrice = (amountCents: number, fallbackLocalCents?: number | null, undiscountedCents?: number) =>
    formatBuyerLocalOrSetPrice(amountCents, buyerLocalContext, { fallbackLocalCents, undiscountedCents });

  const recurrenceLabel = recurrence
    ? formatRecurrenceWithDuration(recurrence.id, recurrence.duration_in_months)
    : null;

  const priceTag = (
    <>
      {oldPrice != null ? (
        <>
          <s>{formatDisplayPrice(oldPrice, buyerLocalOriginalPriceCents)}</s>{" "}
        </>
      ) : null}
      {formatDisplayPrice(price, buyerLocalPriceCents, undiscountedPrice)}
      {isPayWhatYouWant ? "+" : null}
      {recurrenceLabel ? ` ${recurrenceLabel}` : null}
    </>
  );
  // The borders draw the notch of a tag with one line. On phones a tag can wrap, so a clip path draws it at any height.
  const notchClasses =
    "border-r-transparent border-[calc(0.5lh+--spacing(1))] border-l-1 max-sm:w-4 max-sm:border-0 max-sm:[clip-path:polygon(0_0,100%_0,1px_50%,100%_100%,0_100%)]";

  return (
    <div itemScope itemProp="offers" itemType="https://schema.org/Offer" className="flex shrink-0 items-center">
      <div className="relative grid grid-flow-col border border-r-0 border-border">
        <div
          className="bg-accent-with-text px-2 py-1 whitespace-nowrap text-accent-foreground max-sm:wrap-normal max-sm:whitespace-normal"
          itemProp="price"
          content={formatPriceCentsWithoutCurrencySymbolAndComma(currencyCode, price)}
        >
          {priceTag}
        </div>
        <div className={classNames("border-border max-sm:bg-border", notchClasses)} />
        <div
          className={classNames(
            "absolute top-0 right-px bottom-0 border-accent-with-text max-sm:bg-accent-with-text",
            notchClasses,
          )}
        />
      </div>
      <link itemProp="url" href={url} />
      <div itemProp="availability" className="hidden">
        {`https://schema.org/${isSalesLimited ? "LimitedAvailability" : "InStock"}`}
      </div>
      <div itemProp="priceCurrency" className="hidden">
        {currencyCode.toUpperCase()}
      </div>
      {creatorName ? (
        <div itemProp="seller" itemType="https://schema.org/Person" className="hidden">
          <div itemProp="name" className="hidden">
            {creatorName}
          </div>
        </div>
      ) : null}
    </div>
  );
};
