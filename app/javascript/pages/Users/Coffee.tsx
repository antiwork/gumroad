import { router, usePage } from "@inertiajs/react";
import * as React from "react";

import { incrementProductViews } from "$app/data/view_event";
import { CreatorProfile } from "$app/parsers/profile";
import { cast } from "$app/utils/cast";
import { SellerAnalyticsProps, trackSellerPurchaseEvent } from "$app/utils/user_analytics";

import { Product, Purchase } from "$app/components/Product";
import { CoffeeProduct } from "$app/components/Product/CoffeeProduct";
import { Layout as ProfileLayout } from "$app/components/Profile/Layout";
import { useAddThirdPartyAnalytics } from "$app/components/useAddThirdPartyAnalytics";
import { useOriginalLocation } from "$app/components/useOriginalLocation";
import { useRunOnce } from "$app/components/useRunOnce";

type Props = {
  product: Product;
  purchase: Purchase | null;
  creator_profile: CreatorProfile;
  // Set only on the first page view after checkout.
  finished_purchase: {
    id: string;
    product_permalink: string;
    product_has_third_party_analytics: boolean;
    seller_analytics: SellerAnalyticsProps | null;
  } | null;
};

export default function CoffeePage() {
  const { product, purchase, creator_profile, finished_purchase } = cast<Props>(usePage().props);
  const { searchParams } = new URL(useOriginalLocation());
  const addThirdPartyAnalytics = useAddThirdPartyAnalytics();

  // The coffee page is served from /coffee rather than /l/:permalink, so nothing else records its
  // views and the seller's analytics stay at zero. Same call the standard product page makes.
  useRunOnce(() => {
    void incrementProductViews({ permalink: product.permalink, recommendedBy: searchParams.get("recommended_by") });
  });

  useRunOnce(() => {
    if (!finished_purchase) return;
    // The back button restores the page with its saved props, which would report the sale again.
    router.replaceProp("finished_purchase", null);

    if (finished_purchase.product_has_third_party_analytics)
      addThirdPartyAnalytics({
        permalink: finished_purchase.product_permalink,
        location: "receipt",
        purchaseId: finished_purchase.id,
      });
    if (finished_purchase.seller_analytics) trackSellerPurchaseEvent(finished_purchase.seller_analytics);
  });

  return (
    <ProfileLayout
      creatorProfile={creator_profile}
      hideFollowForm
      currencySelector
      shownCurrency={product.buyer_currency_display?.buyer_currency_shown}
    >
      {/* Gutter outside the cap, as SectionLayout has it. Must stay a growing flex child:
          CoffeeProduct's `grow content-center` only fills the page while its parent grows. */}
      <div className="flex grow flex-col px-4">
        <CoffeeProduct product={product} purchase={purchase} className="mx-auto w-full max-w-6xl" />
      </div>
    </ProfileLayout>
  );
}
CoffeePage.loggedInUserLayout = true;
