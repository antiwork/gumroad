import { Star } from "@boxicons/react";
import * as React from "react";

import { CardProduct, Ratings } from "$app/parsers/product";
import { classNames } from "$app/utils/classNames";
import { formatOrderOfMagnitude } from "$app/utils/formatOrderOfMagnitude";
import { trackBuyerCurrencyDisplayView } from "$app/utils/user_analytics";

import { AuthorByline } from "$app/components/Product/AuthorByline";
import { PriceTag } from "$app/components/Product/PriceTag";
import { Ribbon } from "$app/components/Product/Ribbon";
import { Thumbnail } from "$app/components/Product/Thumbnail";
import { Pill } from "$app/components/ui/Pill";
import { ProductCard, ProductCardFigure, ProductCardFooter, ProductCardHeader } from "$app/components/ui/ProductCard";
import { StretchedLink } from "$app/components/ui/StretchedLink";
import { useRunOnce } from "$app/components/useRunOnce";

export const Card = ({
  product,
  badge,
  footerAction,
  eager,
}: {
  product: CardProduct;
  badge?: React.ReactNode;
  footerAction?: React.ReactNode;
  eager?: boolean | undefined;
}) => {
  useRunOnce(() => trackBuyerCurrencyDisplayView(product.seller?.id, product.buyer_currency_display));

  return (
    <ProductCard>
      <ProductCardFigure>
        <Thumbnail url={product.thumbnail_url} nativeType={product.native_type} eager={eager} />
      </ProductCardFigure>
      {product.quantity_remaining != null ? <Ribbon>{product.quantity_remaining} left</Ribbon> : null}
      <ProductCardHeader>
        <StretchedLink href={product.url}>
          {/* dir="auto" on product names lets RTL text (Hebrew, Arabic) pick its own
              base direction (gumroad-private#1259). */}
          <h4 itemProp="name" dir="auto" className="line-clamp-4 lg:text-xl">
            {product.name}
          </h4>
        </StretchedLink>
        {product.seller ? (
          <AuthorByline
            name={product.seller.name}
            profileUrl={product.seller.profile_url}
            avatarUrl={product.seller.avatar_url ?? undefined}
            isTopCreator={product.seller.is_verified}
          />
        ) : null}
        {product.ratings?.count ? <Rating ratings={product.ratings} /> : null}
      </ProductCardHeader>
      {/* On phones the price has the whole width and the footer action goes below it. */}
      <ProductCardFooter className="max-sm:flex-wrap">
        <div
          className={classNames(
            "flex-1 p-4 max-sm:basis-full max-sm:border-r-0",
            product.sale_label && "flex flex-wrap items-center gap-2",
          )}
        >
          <PriceTag
            url={product.url}
            currencyCode={product.currency_code}
            price={product.price_cents}
            oldPrice={product.original_price_cents ?? undefined}
            isPayWhatYouWant={product.is_pay_what_you_want}
            isSalesLimited={product.is_sales_limited}
            recurrence={
              product.recurrence
                ? { id: product.recurrence, duration_in_months: product.duration_in_months }
                : undefined
            }
            creatorName={product.seller?.name}
            buyerCurrency={product.buyer_currency}
            buyerLocalCurrencyRate={product.buyer_local_currency_rate}
            buyerLocalCurrencySubunitToUnit={product.buyer_local_currency_subunit_to_unit}
            buyerLocalPriceCents={product.buyer_local_price_cents}
            buyerLocalOriginalPriceCents={product.buyer_local_original_price_cents}
          />
          {product.sale_label ? <SaleLabel label={product.sale_label} /> : null}
        </div>
        {footerAction}
      </ProductCardFooter>
      {badge}
    </ProductCard>
  );
};

export const HorizontalCard = ({ product, big, eager }: { product: CardProduct; big?: boolean; eager?: boolean }) => {
  useRunOnce(() => trackBuyerCurrencyDisplayView(product.seller?.id, product.buyer_currency_display));

  return (
    <ProductCard className="lg:flex-row">
      <ProductCardFigure className="lg:h-full lg:rounded-l lg:rounded-tr-none lg:border-r lg:border-b-0 [&_img]:lg:h-0 [&_img]:lg:min-h-full lg:[&_img]:w-auto">
        <Thumbnail url={product.thumbnail_url} nativeType={product.native_type} eager={eager} />
      </ProductCardFigure>
      {product.quantity_remaining !== null ? <Ribbon>{product.quantity_remaining} left</Ribbon> : null}
      <section className="flex flex-1 flex-col lg:gap-8 lg:px-6 lg:py-4">
        <ProductCardHeader className="lg:border-b-0 lg:p-0">
          <StretchedLink href={product.url} draggable="false">
            {big ? (
              <h2 itemProp="name" dir="auto" className="line-clamp-3 gap-3">
                {product.name}
              </h2>
            ) : (
              <h3 itemProp="name" dir="auto" className="truncate">
                {product.name}
              </h3>
            )}
          </StretchedLink>
          <small className={classNames("hidden text-muted lg:block", big ? "lg:line-clamp-6" : "truncate")}>
            {product.description}
          </small>
          {product.seller ? (
            <AuthorByline
              name={product.seller.name}
              profileUrl={product.seller.profile_url}
              avatarUrl={product.seller.avatar_url ?? undefined}
              isTopCreator={product.seller.is_verified}
            />
          ) : null}
        </ProductCardHeader>
        <ProductCardFooter className="items-center max-lg:flex-col max-lg:items-stretch max-lg:divide-x-0 max-lg:divide-y lg:divide-x-0">
          <div className={classNames("flex-1 p-4 lg:p-0", product.sale_label && "flex flex-wrap items-center gap-2")}>
            <PriceTag
              url={product.url}
              currencyCode={product.currency_code}
              price={product.price_cents}
              oldPrice={product.original_price_cents ?? undefined}
              isPayWhatYouWant={product.is_pay_what_you_want}
              isSalesLimited={product.is_sales_limited}
              recurrence={
                product.recurrence
                  ? { id: product.recurrence, duration_in_months: product.duration_in_months }
                  : undefined
              }
              creatorName={product.seller?.name}
              buyerCurrency={product.buyer_currency}
              buyerLocalCurrencyRate={product.buyer_local_currency_rate}
              buyerLocalCurrencySubunitToUnit={product.buyer_local_currency_subunit_to_unit}
              buyerLocalPriceCents={product.buyer_local_price_cents}
              buyerLocalOriginalPriceCents={product.buyer_local_original_price_cents}
            />
            {product.sale_label ? <SaleLabel label={product.sale_label} /> : null}
          </div>
          {product.ratings?.count ? (
            <div className="p-4 lg:p-0">
              <Rating ratings={product.ratings} />
            </div>
          ) : null}
        </ProductCardFooter>
      </section>
    </ProductCard>
  );
};

const Rating = ({ ratings, style }: { ratings: Ratings; style?: React.CSSProperties }) => (
  <div className="flex shrink-0 items-center gap-1" aria-label="Rating" style={style}>
    <Star pack="filled" className="size-5" />
    <span className="rating-average">{ratings.average.toFixed(1)}</span>
    <span title={`${ratings.count} ${ratings.count === 1 ? "rating" : "ratings"}`}>
      {`(${formatOrderOfMagnitude(ratings.count, 1)})`}
    </span>
  </div>
);

const SaleLabel = ({ label }: { label: string }) => (
  <Pill size="small" color="primary" className="min-w-0" data-testid="sale-label">
    <span className="truncate">{label}</span>
  </Pill>
);
