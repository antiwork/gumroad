import { Dollar, UserCircle } from "@boxicons/react";
import * as React from "react";

import { formatPriceCentsWithCurrencySymbol } from "$app/utils/currency";

import { useLoggedInUser } from "$app/components/LoggedInUser";
import { Card, CardContent } from "$app/components/ui/Card";
import { Placeholder } from "$app/components/ui/Placeholder";
import { useUserAgentInfo } from "$app/components/UserAgent";
type SaleItemDetails = {
  price_cents: number;
  email: string;
  full_name: string | null;
  product_name: string;
  product_unique_permalink: string;
};

type FollowItemDetails = { email: string; name: string | null };

export type ActivityItem =
  | { type: "new_sale"; timestamp: string; details: SaleItemDetails }
  | { type: "follower_added" | "follower_removed"; timestamp: string; details: FollowItemDetails };

const Sale = ({ details: { price_cents, product_name, product_unique_permalink } }: { details: SaleItemDetails }) => (
  <>
    <Dollar className="size-5 text-green" />
    <span>
      New sale of <a href={Routes.short_link_path({ id: product_unique_permalink })}>{product_name}</a> for{" "}
      {formatPriceCentsWithCurrencySymbol("usd", price_cents, { symbolFormat: "short", noCentsIfWhole: true })}
    </span>
  </>
);

const Follow = ({ details: { email, name } }: { details: FollowItemDetails }) => (
  <>
    <UserCircle pack="filled" className="size-5" />
    <span> New follower {name || email} added</span>
  </>
);

const FollowRemoved = ({ details: { email, name } }: { details: FollowItemDetails }) => (
  <>
    <UserCircle pack="filled" className="size-5" />
    <span> Follower {name || email} removed</span>
  </>
);

/** The icon and sentence for one activity item, without its time. */
export const ActivityItemSummary = ({ item }: { item: ActivityItem }) => {
  switch (item.type) {
    case "new_sale":
      return <Sale details={item.details} />;
    case "follower_added":
      return <Follow details={item.details} />;
    case "follower_removed":
      return <FollowRemoved details={item.details} />;
  }
};

export const ActivityFeed = ({ items }: { items: ActivityItem[] }) => {
  const loggedInUser = useLoggedInUser();
  const userAgentInfo = useUserAgentInfo();

  if (!items.length) {
    return (
      <Placeholder>
        <p>
          Followers and sales will show up here as they come in.
          {loggedInUser?.policies.product.create ? (
            <span>
              {" "}
              For now, <a href={Routes.products_path()}>create a product</a> or{" "}
              <a href={Routes.profile_path()}>customize your profile</a>
            </span>
          ) : null}
        </p>
      </Placeholder>
    );
  }

  return (
    <Card>
      {items.map((item, i) => (
        <CardContent key={i}>
          <span className="flex grow gap-3">
            <ActivityItemSummary item={item} />
          </span>
          <span className="text-muted" suppressHydrationWarning>
            {new Date(item.timestamp).toLocaleString(userAgentInfo.locale, {
              dateStyle: "medium",
              timeStyle: "short",
            })}
          </span>
        </CardContent>
      ))}
    </Card>
  );
};
