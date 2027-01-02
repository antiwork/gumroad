// @vitest-environment happy-dom
import { router } from "@inertiajs/react";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { bundleArchiveFailedMessage, getFolderArchiveDownloadUrl, saveLastContentPage } from "$app/data/products";

import { DomainSettingsProvider } from "$app/components/DomainSettings";
import { resetZipDownloadsForTests } from "$app/components/Download/ZipDownloads";
import { showAlert } from "$app/components/server-components/Alert";
import { useIsAboveBreakpoint } from "$app/components/useIsAboveBreakpoint";

import { scrollWithinScrollableAncestor } from "./contentPageNavigation";
import { ContentProps, WithContent } from "./WithContent";

const mocks = vi.hoisted(() => ({
  saveLastContentPage: vi.fn(() => Promise.resolve({ success: true })),
}));

// vite.config.ts's `define` replaces the bare `SSR` identifier at build time; vitest doesn't run it.
vi.stubGlobal("SSR", false);

vi.mock("$app/data/products", async (importOriginal) => ({
  ...(await importOriginal<typeof import("$app/data/products")>()),
  saveLastContentPage: mocks.saveLastContentPage,
  getFolderArchiveDownloadUrl: vi.fn(),
  getProductFileDownloadInfos: vi.fn(),
}));

// The real Layout renders the product page around the content; this test is about the header actions, the
// page list and the URL, all of which the layout only has to mount.
vi.mock("$app/components/DownloadPage/Layout", () => ({
  Layout: ({
    headerActions,
    pageList,
    children,
  }: {
    headerActions?: React.ReactNode;
    pageList?: React.ReactNode;
    children: React.ReactNode;
  }) => (
    <div>
      {headerActions ? <div role="toolbar">{headerActions}</div> : null}
      {pageList}
      {children}
    </div>
  ),
}));

vi.mock("$app/components/useIsAboveBreakpoint", () => ({ useIsAboveBreakpoint: vi.fn(() => true) }));

vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));
vi.mock("$app/components/useAddThirdPartyAnalytics", () => ({ useAddThirdPartyAnalytics: () => vi.fn() }));
vi.mock("$app/components/useReactNativeMessage", () => ({ useReactNativeMessage: () => {} }));
vi.mock("$app/utils/user_analytics", () => ({ trackSellerPurchaseEvent: vi.fn() }));

vi.mock("./contentPageNavigation", async (importOriginal) => {
  const actual = await importOriginal<typeof import("./contentPageNavigation")>();
  return { ...actual, scrollWithinScrollableAncestor: vi.fn(actual.scrollWithinScrollableAncestor) };
});

const page = (pageId: string, title: string) => ({
  id: pageId,
  page_id: pageId,
  variant_id: null,
  title,
  description: { type: "doc", content: [{ type: "paragraph", content: [{ type: "text", text: `${title} body` }] }] },
  updated_at: "2026-10-01T00:00:00Z",
});

const content = (lastContentPageId: string | null): ContentProps => ({
  rich_content_pages: [page("page-a", "Lesson 1"), page("page-b", "Lesson 2"), page("page-c", "Lesson 3")],
  last_content_page_id: lastContentPageId,
  license: null,
  content_items: [],
  bundle_products: [],
  is_bundle_page: false,
  posts: [],
  video_transcoding_info: null,
  custom_receipt: null,
  discord: null,
  hide_gumroad_app_links: false,
  ios_app_url: "",
  android_app_url: "",
  download_all_button: null,
  community_chat_url: null,
});

const purchaseProps = () => ({
  id: "purchase-1",
  receipt_purchase_id: null,
  email: "buyer@example.com",
  free: false,
  seller_name: "Seller",
  email_digest: "digest",
  is_archived: false,
  has_invoice: false,
  product_id: "product-1",
  product_permalink: "course",
  product_name: "Course",
  variant_id: null,
  product_long_url: null,
  created_at: "2026-10-01T00:00:00Z",
  allows_review: false,
  product_available: true,
  disable_reviews_after_year: false,
  review: null,
  review_account_name: null,
  membership: null,
  purchase_custom_fields: [],
  call: null,
});

const renderPage = (
  contentProps: ContentProps,
  purchase: ReturnType<typeof purchaseProps> | null = purchaseProps(),
  isMobileAppWebView = false,
) =>
  render(
    <DomainSettingsProvider
      value={{
        scheme: "https",
        appDomain: "app.gumroad.com",
        rootDomain: "gumroad.com",
        shortDomain: "gumroad.link",
        discoverDomain: "discover.gumroad.com",
        thirdPartyAnalyticsDomain: "gumroad.com",
        apiDomain: "api.gumroad.com",
      }}
    >
      <WithContent
        content={contentProps}
        product_has_third_party_analytics={null}
        seller_analytics={null}
        content_unavailability_reason_code={null}
        is_mobile_app_web_view={isMobileAppWebView}
        terms_page_url="https://gumroad.com/terms"
        token="token"
        redirect_id="redirect-1"
        add_to_library_option="none"
        purchase={purchase}
      />
    </DomainSettingsProvider>,
  );

const selectedTitle = () =>
  screen.getAllByRole("tab").find((tab) => tab.getAttribute("aria-selected") === "true")?.textContent;

describe("DownloadPage content navigation", () => {
  beforeEach(() => {
    window.history.replaceState(null, "", "/d/token");
    vi.mocked(useIsAboveBreakpoint).mockReturnValue(true);
    mocks.saveLastContentPage.mockClear();
    vi.mocked(scrollWithinScrollableAncestor).mockClear();
  });

  afterEach(() => cleanup());

  it("opens when a page holds a file embed with a numeric id", () => {
    const numericEmbed = { type: "fileEmbed", attrs: { id: 6.994154140684721e31 } };
    renderPage({
      ...content(null),
      rich_content_pages: [
        { ...page("page-a", "Lesson 1"), description: { type: "doc", content: [numericEmbed] } },
        page("page-b", "Lesson 2"),
      ],
    });

    expect(selectedTitle()).toBe("Lesson 1");
  });

  // A refresh has to land on the page the buyer was reading, which the URL carries.
  it("opens the page named in the URL", () => {
    window.history.replaceState(null, "", "/d/token?page=page-c");

    renderPage(content(null));

    expect(selectedTitle()).toBe("Lesson 3");
  });

  it("prefers the page in the URL over the page saved on the purchase", () => {
    window.history.replaceState(null, "", "/d/token?page=page-a");

    renderPage(content("page-c"));

    expect(selectedTitle()).toBe("Lesson 1");
  });

  it("falls back to the page saved on the purchase when the URL has none", () => {
    renderPage(content("page-b"));

    expect(selectedTitle()).toBe("Lesson 2");
  });

  it("puts the clicked page in the URL and saves it on the purchase", () => {
    renderPage(content(null));

    fireEvent.click(screen.getByText("Lesson 3"));

    expect(new URL(window.location.href).searchParams.get("page")).toBe("page-c");
    expect(saveLastContentPage).toHaveBeenCalledWith("token", "page-c");
  });

  // The URL is the only copy for a buyer with no purchase behind the link (a guest checkout link),
  // so a refresh for them depends on it entirely.
  it("still remembers the clicked page in the URL without a purchase", () => {
    renderPage(content(null), null);

    fireEvent.click(screen.getByText("Lesson 2"));

    expect(new URL(window.location.href).searchParams.get("page")).toBe("page-b");
    expect(saveLastContentPage).not.toHaveBeenCalled();
  });

  it("scrolls the page list to the page it opened on", () => {
    window.history.replaceState(null, "", "/d/token?page=page-c");

    renderPage(content(null));

    const firstCall = vi.mocked(scrollWithinScrollableAncestor).mock.calls[0];
    expect(firstCall?.[0].dataset.contentPageId).toBe("page-c");
  });

  // An Arabic or Hebrew title has to pick its own direction, or a number in it lands on the wrong
  // side of the words.
  it("lets each page title pick its own text direction", () => {
    renderPage({
      ...content(null),
      rich_content_pages: [page("page-a", "تقديم 1"), page("page-b", "Lesson 2")],
    });

    const rtlTitle = screen.getByText("تقديم 1");
    expect(rtlTitle.getAttribute("dir")).toBe("auto");

    const ltrTitle = screen.getByText("Lesson 2");
    expect(ltrTitle.getAttribute("dir")).toBe("auto");
  });

  // On mobile the list lives in a popover that mounts closed, so opening it is the moment the buyer
  // needs the checked page in view.
  it("opens the mobile table of contents on the page it opened on", async () => {
    window.history.replaceState(null, "", "/d/token?page=page-c");
    vi.mocked(useIsAboveBreakpoint).mockReturnValue(false);

    renderPage(content(null));
    vi.mocked(scrollWithinScrollableAncestor).mockClear();

    fireEvent.click(screen.getByLabelText("Table of Contents"));

    await waitFor(() => {
      const items = Array.from(document.querySelectorAll<HTMLElement>("[role=menuitemradio]"));
      expect(items.map((item) => item.getAttribute("aria-checked"))).toEqual(["false", "false", "true"]);
    });

    await waitFor(() => expect(scrollWithinScrollableAncestor).toHaveBeenCalled());
    const firstCall = vi.mocked(scrollWithinScrollableAncestor).mock.calls[0];
    expect(firstCall?.[0].dataset.contentPageId).toBe("page-c");
  });
});

describe("DownloadPage bundle products", () => {
  const bundle = (isBundlePage: boolean): ContentProps => ({
    ...content(null),
    bundle_products: [
      {
        id: "loops",
        name: "Drum loops",
        thumbnail_url: null,
        url: "https://example.com/d/loops",
        url_redirect_external_id: "loops-id==",
      },
    ],
    is_bundle_page: isBundlePage,
  });

  beforeEach(() => {
    window.history.replaceState(null, "", "/d/token");
    vi.mocked(useIsAboveBreakpoint).mockReturnValue(true);
  });

  afterEach(() => {
    cleanup();
    resetZipDownloadsForTests();
  });

  it("puts the bundle's own content first, then the products in the bundle", () => {
    const { container } = renderPage(bundle(true));

    expect(screen.getByRole("heading", { name: "Products in this bundle" })).toBeTruthy();
    expect(screen.getByRole("link", { name: "View content" }).getAttribute("href")).toBe("https://example.com/d/loops");
    const text = container.textContent;
    expect(text.indexOf("Lesson 1 body")).toBeLessThan(text.indexOf("Drum loops"));
  });

  it("tells the mobile app which purchase to open", () => {
    renderPage(bundle(true), purchaseProps(), true);

    expect(screen.getByRole("link", { name: "View content" }).getAttribute("href")).toBe(
      "https://example.com/d/loops?display=mobile_app&url_redirect_external_id=loops-id%3D%3D",
    );
  });

  // A guest's page of a bundle with nothing of its own, or of a product sold before it became a bundle.
  it("keeps the products above the content on any other page", () => {
    const { container } = renderPage(bundle(false));

    expect(screen.queryByRole("heading", { name: "Products in this bundle" })).toBeNull();
    const text = container.textContent;
    expect(text.indexOf("Drum loops")).toBeLessThan(text.indexOf("Lesson 1 body"));
  });

  it("downloads the whole bundle as one ZIP", async () => {
    vi.stubGlobal("Routes", { url_redirect_download_archive_path: (token: string) => `/zip/${token}` });
    vi.mocked(getFolderArchiveDownloadUrl).mockResolvedValue({ url: null, status: "failed", reason: "too_large" });
    renderPage({ ...bundle(true), download_all_button: { name: "Drum bundle" } });

    fireEvent.click(screen.getByRole("button", { name: "Download all" }));

    expect(await screen.findByText(bundleArchiveFailedMessage({ url: null, reason: "too_large" }))).toBeTruthy();
    expect(getFolderArchiveDownloadUrl).toHaveBeenCalledWith("/zip/token", expect.any(AbortSignal));
  });
});

describe("DownloadPage commission deliverables", () => {
  beforeEach(() => {
    window.history.replaceState(null, "", "/d/token");
    vi.mocked(useIsAboveBreakpoint).mockReturnValue(true);
  });

  afterEach(() => {
    cleanup();
    delete window.ReactNativeWebView;
  });

  const file = {
    type: "file" as const,
    file_name: "CV final",
    description: null,
    extension: "PDF",
    file_size: 57712,
    pagelength: null,
    duration: null,
    id: "signed-1",
    download_url: "https://example.com/cv.pdf",
    view_url: null,
    stream_url: null,
    kindle_data: null,
    latest_media_location: null,
    content_length: null,
    read_url: null,
    external_link_url: null,
    subtitle_files: [],
    pdf_stamp_enabled: false,
    processing: false,
    thumbnail_url: null,
    width: null,
    height: null,
  };

  it("shows deliverables above the first page without navigating", () => {
    const { container } = renderPage({ ...content(null), commission_deliverables: [file] });
    expect(screen.getByRole("heading", { name: "Downloads" })).toBeTruthy();
    expect(container.textContent).toContain("CV final");
    expect(container.textContent).toContain("Lesson 1 body");
  });

  it("shows no Downloads section when the commission is not completed", () => {
    renderPage(content(null));
    expect(screen.queryByRole("heading", { name: "Downloads" })).toBeNull();
  });

  // Mobile web and app WebViews older than the page-navigation bridge have no way to reach a
  // second content page, so the section has to be present in the page HTML on both.
  it("shows the deliverables on mobile web, below the desktop breakpoint", () => {
    vi.mocked(useIsAboveBreakpoint).mockReturnValue(false);

    const { container } = renderPage({ ...content(null), commission_deliverables: [file] });

    expect(screen.getByRole("heading", { name: "Downloads" })).toBeTruthy();
    expect(container.textContent).toContain("CV final");
  });

  it("shows the deliverables on an old mobile app WebView, above the page content", () => {
    vi.mocked(useIsAboveBreakpoint).mockReturnValue(false);
    window.ReactNativeWebView = { postMessage: vi.fn() };
    const { container } = renderPage({ ...content(null), commission_deliverables: [file] }, purchaseProps(), true);

    // Inside the app the bottom page nav is hidden, so page 1 is all the buyer can reach.
    expect(screen.queryByRole("navigation")).toBeNull();
    expect(screen.getByRole("heading", { name: "Downloads" })).toBeTruthy();
    // The fix is the position: the deliverables come before the page body, so page 1 alone is enough.
    const text = container.textContent;
    expect(text.indexOf("CV final")).toBeLessThan(text.indexOf("Lesson 1 body"));
  });

  // UrlRedirect#rich_content_json also appends this page, embedding the same files.
  const commissionDownloadsPage = {
    id: "",
    page_id: "",
    variant_id: null,
    title: "Downloads",
    description: { type: "doc", content: [{ type: "fileEmbed", attrs: { id: file.id } }] },
    updated_at: "2026-10-01T00:00:00Z",
  };

  const expectDeliverablesListedOnceOnDownloadsPage = async () => {
    await waitFor(() => expect(document.querySelector("[data-node-view-wrapper]")).not.toBeNull());
    expect(screen.getAllByText("CV final")).toHaveLength(1);
    expect(screen.queryByRole("heading", { name: "Downloads" })).toBeNull();
  };

  it("lists deliverables once when the commission Downloads page is the only page", async () => {
    renderPage({
      ...content(null),
      rich_content_pages: [commissionDownloadsPage],
      content_items: [file],
      commission_deliverables: [file],
    });
    await expectDeliverablesListedOnceOnDownloadsPage();
  });

  // Sellers often leave the intake page untitled and text-only, so page 1 has no files of its own.
  it("lists deliverables once after navigating from an untitled intake page to the commission Downloads page", async () => {
    renderPage({
      ...content(null),
      rich_content_pages: [{ ...page("page-a", "Intake"), title: null }, commissionDownloadsPage],
      content_items: [file],
      commission_deliverables: [file],
    });
    expect(screen.getByRole("tab", { name: /Untitled/u }).getAttribute("aria-selected")).toBe("true");
    expect(screen.getByRole("heading", { name: "Downloads" })).toBeTruthy();

    fireEvent.click(screen.getByRole("tab", { name: /Downloads/u }));

    await expectDeliverablesListedOnceOnDownloadsPage();
  });
});

describe("DownloadPage header actions", () => {
  beforeEach(() => window.history.replaceState(null, "", "/d/token"));

  afterEach(() => cleanup());

  it("offers the Gumroad app", () => {
    renderPage(content(null));

    expect(screen.getByRole("button", { name: "Get Gumroad app" })).toBeTruthy();
  });

  it("passes none when the seller hides the app button and no other button shows", () => {
    renderPage({ ...content(null), hide_gumroad_app_links: true });

    expect(screen.queryByRole("toolbar")).toBeNull();
  });

  it("keeps the other buttons when the seller hides the app button", () => {
    renderPage({ ...content(null), hide_gumroad_app_links: true, community_chat_url: "/communities/course" });

    expect(screen.getByRole("toolbar").textContent).toBe("Community");
  });
});

describe("DownloadPage receipt alert", () => {
  afterEach(() => {
    cleanup();
    vi.restoreAllMocks();
  });

  it("says the buyer signed up with the seller for free", () => {
    window.history.replaceState(null, "", "/d/token?receipt=true");
    vi.spyOn(router, "replace").mockImplementation(() => {});

    renderPage(content(null), { ...purchaseProps(), free: true, seller_name: "Ana" });

    expect(showAlert).toHaveBeenCalledWith(
      "You signed up with Ana for free. We emailed the details to buyer@example.com.",
      "success",
    );
  });
});
