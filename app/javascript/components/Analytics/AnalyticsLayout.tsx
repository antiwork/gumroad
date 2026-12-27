import { Link } from "@inertiajs/react";
import * as React from "react";

import { assertDefined } from "$app/utils/assert";

import { useLoggedInUser } from "$app/components/LoggedInUser";
import { PageHeader } from "$app/components/ui/PageHeader";
import { Tabs, Tab } from "$app/components/ui/Tabs";

export const AnalyticsLayout = ({
  selectedTab,
  children,
  actions,
  title = "Analytics",
  showTabs = true,
  empty,
  headerClassName,
}: {
  empty?: boolean;
  selectedTab: "following" | "sales" | "churn" | "utm_links";
  children: React.ReactNode;
  actions?: React.ReactNode;
  title?: string;
  showTabs?: boolean;
  headerClassName?: string;
}) => {
  const user = assertDefined(useLoggedInUser());

  return (
    <div>
      <PageHeader
        title={title}
        actions={actions}
        {...(empty && { empty })}
        {...(headerClassName && { className: headerClassName })}
      >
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
      {children}
    </div>
  );
};
