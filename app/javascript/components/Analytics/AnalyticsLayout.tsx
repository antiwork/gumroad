import { Link } from "@inertiajs/react";
import * as React from "react";

import { assertDefined } from "$app/utils/assert";

import { useLoggedInUser } from "$app/components/LoggedInUser";
import { useHasPageSearchHost } from "$app/components/PageSearch";
import { PageHeader } from "$app/components/ui/PageHeader";
import { Tabs, Tab } from "$app/components/ui/Tabs";

export const AnalyticsLayout = ({
  selectedTab,
  children,
  actions,
  filters,
  title = "Analytics",
  showTabs = true,
  empty,
}: {
  empty?: boolean;
  selectedTab: "following" | "sales" | "churn" | "utm_links";
  children: React.ReactNode;
  actions?: React.ReactNode;
  // Controls that change what the page shows. With the dashboard search bar they sit under the tabs,
  // where they can wrap without moving the tabs.
  filters?: React.ReactNode;
  title?: string;
  showTabs?: boolean;
}) => {
  const user = assertDefined(useLoggedInUser());
  // With the dashboard search bar a tabbed page's header keeps only the title and tabs, and its
  // controls share one row under it: filters at the start, where they can wrap, and actions at the end.
  const controlsBelowHeader = useHasPageSearchHost() && showTabs;
  const headerActions = controlsBelowHeader ? undefined : filters ? (
    <>
      {filters}
      {actions}
    </>
  ) : (
    actions
  );
  const rowActions = controlsBelowHeader && !empty ? actions : null;

  return (
    <div>
      <PageHeader title={title} inNav={showTabs} actions={headerActions} {...(empty && { empty })}>
        {showTabs ? (
          <Tabs>
            <Tab asChild isSelected={selectedTab === "following"}>
              <Link href={Routes.audience_dashboard_path()}>Following</Link>
            </Tab>
            <Tab asChild isSelected={selectedTab === "sales"}>
              <Link href={Routes.sales_dashboard_path()}>Sales</Link>
            </Tab>
            {user.policies.churn.show ? (
              <Tab asChild isSelected={selectedTab === "churn"}>
                <Link href={Routes.churn_dashboard_path()}>Churn</Link>
              </Tab>
            ) : null}
            {user.policies.utm_link.index ? (
              <Tab asChild isSelected={selectedTab === "utm_links"}>
                <Link href={Routes.dashboard_utm_links_path()}>Links</Link>
              </Tab>
            ) : null}
          </Tabs>
        ) : null}
      </PageHeader>
      {controlsBelowHeader && (filters || rowActions) ? (
        <div className="flex flex-wrap items-start gap-2 px-4 pt-4 md:px-8 md:pt-8">
          {filters ? (
            <div role="group" aria-label="Filters" className="flex flex-wrap gap-2">
              {filters}
            </div>
          ) : null}
          {rowActions ? <div className="ml-auto flex flex-wrap gap-2">{rowActions}</div> : null}
        </div>
      ) : null}
      {children}
    </div>
  );
};
