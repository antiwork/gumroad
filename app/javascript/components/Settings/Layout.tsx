import { Link, usePage } from "@inertiajs/react";
import * as React from "react";

import { settingPaths, settingTitles, type SettingPage as Page } from "$app/parsers/settings";

import { Button } from "$app/components/Button";
import { useHasPageSearchHost } from "$app/components/PageSearch";
import { FormActions } from "$app/components/ui/FormActions";
import { PageHeader } from "$app/components/ui/PageHeader";
import { Tabs, Tab } from "$app/components/ui/Tabs";
import { useReactNativeMessage } from "$app/components/useReactNativeMessage";

// The connector page is the public setup page at /mcp, not a Settings page, so this is a plain link
// out of Settings rather than a route. It opens in a new tab so the seller keeps this page.
const ConnectorTab = () => (
  <Tab isSelected={false} asChild>
    <a href={Routes.mcp_path()} target="_blank" rel="noreferrer">
      AI connectors
      <span aria-hidden="true"> ↗</span>
    </a>
  </Tab>
);

type Props = {
  onSave?: () => void;
  pages: Page[];
  currentPage: Page;
  children: React.ReactNode;
  canUpdate?: boolean;
};

export const postToMobileApp = (message: object) => window.ReactNativeWebView?.postMessage(JSON.stringify(message));

export const Layout = ({ onSave, pages, currentPage, children, canUpdate }: Props) => {
  const isMobileAppWebView = Boolean(usePage<{ is_mobile_app_web_view?: boolean }>().props.is_mobile_app_web_view);

  useReactNativeMessage((data) => {
    if (data.type === "mobileAppSettingsSave") onSave?.();
  });

  const canSave = Boolean(onSave && canUpdate);
  React.useEffect(() => {
    if (!isMobileAppWebView) return;
    postToMobileApp({ type: "settingsCanUpdate", canUpdate: canSave });
  }, [isMobileAppWebView, canSave]);

  // The header sticks to the top of the layout's scrolling <main>. Pad that scroller by the header's
  // height so focus moves and scrollIntoView stop below the header instead of underneath it.
  const headerRef = React.useRef<HTMLDivElement>(null);
  React.useEffect(() => {
    const header = headerRef.current;
    const scroller = header?.parentElement;
    if (!header || !scroller) return;
    const observer = new ResizeObserver(() => (scroller.style.scrollPaddingTop = `${header.offsetHeight}px`));
    observer.observe(header);
    return () => {
      observer.disconnect();
      scroller.style.scrollPaddingTop = "";
    };
  }, []);

  // With the dashboard search bar a wide screen's header has no title, so the button ends the form
  // rather than floating alone above it.
  const saveEndsForm = useHasPageSearchHost();

  if (isMobileAppWebView) return <div>{children}</div>;

  const saveButton = onSave ? (
    <Button color="accent" onClick={onSave} disabled={!canUpdate}>
      Update settings
    </Button>
  ) : null;

  return (
    <>
      <PageHeader ref={headerRef} sticky inNav title="Settings" actions={saveEndsForm ? null : saveButton}>
        <Tabs>
          {pages.map((page) => (
            <React.Fragment key={page}>
              <Tab isSelected={currentPage === page} asChild>
                <Link href={settingPaths[page]()}>{settingTitles[page]}</Link>
              </Tab>
              {page === "authorized_applications" ? <ConnectorTab /> : null}
            </React.Fragment>
          ))}
          {pages.includes("authorized_applications") ? null : <ConnectorTab />}
        </Tabs>
      </PageHeader>
      <div>{children}</div>
      {saveEndsForm && saveButton ? <FormActions inFieldColumn>{saveButton}</FormActions> : null}
    </>
  );
};
