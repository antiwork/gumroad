import * as React from "react";

import { formatOrderOfMagnitude } from "$app/utils/formatOrderOfMagnitude";
import { durationForSelection } from "$app/utils/recurringPricing";

import { Button } from "$app/components/Button";
import {
  CartItem,
  CartState,
  CrossSell,
  getDiscountedPrice,
  getLuluProductNames,
} from "$app/components/Checkout/cartState";
import { LuluNotice } from "$app/components/Checkout/LuluNotice";
import { AuthorByline } from "$app/components/Product/AuthorByline";
import { PriceTag } from "$app/components/Product/PriceTag";
import { ProductCard, ProductCardFigure, ProductCardFooter, ProductCardHeader } from "$app/components/ui/ProductCard";

import { StretchedLink } from "../ui/StretchedLink";

export const CrossSellModal = ({
  crossSell,
  decline,
  accept,
  cart,
}: {
  crossSell: CrossSell;
  accept: () => void;
  decline: () => void;
  cart: CartState;
}) => {
  const product = crossSell.offered_product.product;
  const option = product.options.find(({ id }) => id === crossSell.offered_product.option_id);

  const crossSellCartItem: CartItem = {
    ...crossSell.offered_product,
    quantity: crossSell.offered_product.quantity || 1,
    url_parameters: {},
    referrer: "",
    recommender_model_name: null,
    accepted_offer: crossSell.discount ? { id: crossSell.id, discount: crossSell.discount } : null,
  };
  const acceptedCartItem = cart.items.find(({ accepted_offer }) => accepted_offer?.id === crossSell.id);
  const { price: discountedPrice } = getDiscountedPrice(cart, acceptedCartItem ?? crossSellCartItem);

  return (
    <>
      <div className="grid gap-4">
        <h4 dangerouslySetInnerHTML={{ __html: crossSell.description }} />
        <ProductCard className="lg:flex-row">
          <ProductCardFigure className="lg:w-56 lg:rounded-l lg:rounded-tr-none lg:border-r lg:border-b-0">
            {product.thumbnail_url ? <img src={product.thumbnail_url} /> : null}
          </ProductCardFigure>
          <section className="flex flex-1 flex-col overflow-hidden lg:gap-8 lg:px-6 lg:py-4">
            <ProductCardHeader className="lg:border-b-0 lg:p-0">
              <StretchedLink href={product.url} target="_blank" rel="noreferrer">
                <h3 className="truncate">{option ? `${product.name} - ${option.name}` : product.name}</h3>
              </StretchedLink>
              <AuthorByline
                name={product.creator.name}
                profileUrl={product.creator.profile_url}
                avatarUrl={product.creator.avatar_url}
              />
            </ProductCardHeader>
            <ProductCardFooter className="lg:divide-x-0">
              {crossSell.ratings?.count ? (
                <div className="flex flex-[1_0_max-content] items-center gap-1 p-4 lg:p-0">
                  <span className="rating-average">{crossSell.ratings.average.toFixed(1)}</span>
                  <span>{`(${formatOrderOfMagnitude(crossSell.ratings.count, 1)})`}</span>
                </div>
              ) : null}
              <div className="p-4 lg:p-0">
                <PriceTag
                  currencyCode={product.currency_code}
                  oldPrice={
                    discountedPrice < crossSell.offered_product.price ? crossSell.offered_product.price : undefined
                  }
                  price={discountedPrice}
                  recurrence={
                    product.recurrences
                      ? {
                          id: product.recurrences.default,
                          duration_in_months: durationForSelection(
                            product,
                            (acceptedCartItem ?? crossSellCartItem).renews_after_duration,
                          ),
                        }
                      : undefined
                  }
                  isPayWhatYouWant={product.is_tiered_membership ? !!option?.is_pwyw : !!product.pwyw}
                  isSalesLimited={false}
                  creatorName={product.creator.name}
                />
              </div>
            </ProductCardFooter>
          </section>
        </ProductCard>
        <LuluNotice names={getLuluProductNames(crossSellCartItem)} />
      </div>
      <footer style={{ display: "grid", gap: "var(--spacer-4)", gridTemplateColumns: "1fr 1fr" }}>
        <Button onClick={decline}>
          {crossSell.replace_selected_products ? "Don't upgrade" : "Continue without adding"}
        </Button>
        <Button color="primary" onClick={accept}>
          {crossSell.replace_selected_products ? "Upgrade" : "Add to cart"}
        </Button>
      </footer>
    </>
  );
};
