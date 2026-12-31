import { BarChartBig, CodeAlt, CreditCard, NoteBook } from "@boxicons/react";
import * as React from "react";

import { Tab, TabIcon, Tabs as TabsComponent } from "$app/components/ui/Tabs";

export type Tab = "overlay" | "embed" | "checkout" | "analytics";

export const Tabs = ({
  tab,
  setTab,
  overlayTabpanelUID,
  embedTabpanelUID,
  checkoutTabpanelUID,
  analyticsTabpanelUID,
}: {
  tab: Tab;
  setTab: React.Dispatch<React.SetStateAction<Tab>>;
  overlayTabpanelUID?: string;
  embedTabpanelUID?: string;
  // Without it there is no checkout tab.
  checkoutTabpanelUID?: string | undefined;
  analyticsTabpanelUID?: string;
}) => (
  <TabsComponent variant="buttons">
    <Tab onClick={() => setTab("overlay")} isSelected={tab === "overlay"} aria-controls={overlayTabpanelUID}>
      <TabIcon>
        <NoteBook className="size-5" />
      </TabIcon>
      <div>
        <h4 className="font-bold">Modal Overlay</h4>
        <small className="block text-sm">
          Pop up product information with a familiar and trusted buying experience.
        </small>
      </div>
    </Tab>
    <Tab onClick={() => setTab("embed")} isSelected={tab === "embed"} aria-controls={embedTabpanelUID}>
      <TabIcon>
        <CodeAlt className="size-5" />
      </TabIcon>
      <div>
        <h4 className="font-bold">Embed</h4>
        <small className="block text-sm">Embed on your website, blog posts & more.</small>
      </div>
    </Tab>
    {checkoutTabpanelUID ? (
      <Tab onClick={() => setTab("checkout")} isSelected={tab === "checkout"} aria-controls={checkoutTabpanelUID}>
        <TabIcon>
          <CreditCard className="size-5" />
        </TabIcon>
        <div>
          <h4 className="font-bold">Checkout</h4>
          <small className="block text-sm">Let customers pay without leaving your website.</small>
        </div>
      </Tab>
    ) : null}
    <Tab onClick={() => setTab("analytics")} isSelected={tab === "analytics"} aria-controls={analyticsTabpanelUID}>
      <TabIcon>
        <BarChartBig pack="filled" className="size-5" />
      </TabIcon>
      <div>
        <h4 className="font-bold">Analytics</h4>
        <small className="block text-sm">Count views from a page you host yourself.</small>
      </div>
    </Tab>
  </TabsComponent>
);
