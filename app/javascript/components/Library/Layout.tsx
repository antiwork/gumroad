import { Link } from "@inertiajs/react";
import * as React from "react";

import { PageHeader } from "$app/components/ui/PageHeader";
import { Tabs, Tab } from "$app/components/ui/Tabs";

export const Layout = ({
  selectedTab,
  children,
}: {
  selectedTab: "purchases" | "subscriptions" | "wishlists" | "following_wishlists" | "reviews";
  children: React.ReactNode;
}) => (
  <div className="library">
    <PageHeader title="Library">
      {/* The tab row marks each edge that still has tabs past it. */}
      <Tabs>
        <Tab isSelected={selectedTab === "purchases"} asChild>
          <Link href={Routes.library_path()}>Purchases</Link>
        </Tab>
        <Tab isSelected={selectedTab === "subscriptions"} asChild>
          <Link href={Routes.library_path({ subscriptions_only: true })}>Subscriptions</Link>
        </Tab>
        <Tab isSelected={selectedTab === "wishlists"} asChild>
          <Link href={Routes.wishlists_path()}>Saved</Link>
        </Tab>
        <Tab isSelected={selectedTab === "following_wishlists"} asChild>
          <Link href={Routes.wishlists_following_index_path()}>Following</Link>
        </Tab>
        <Tab isSelected={selectedTab === "reviews"} asChild>
          <Link href={Routes.reviews_path()}>Reviews</Link>
        </Tab>
      </Tabs>
    </PageHeader>
    {children}
  </div>
);
Layout.displayName = "Layout";
