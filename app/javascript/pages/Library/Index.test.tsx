// @vitest-environment happy-dom
// @vitest-environment-options { "settings": { "disableIframePageLoading": true, "handleDisabledFileLoadingAsSuccess": true } }
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { ResponseError } from "$app/utils/request";

import { DomainSettingsProvider } from "$app/components/DomainSettings";
import { LoggedInUserProvider } from "$app/components/LoggedInUser";
import { showAlert } from "$app/components/server-components/Alert";
import { UserAgentProvider } from "$app/components/UserAgent";

import LibraryPage, { Result, SearchParams } from "./Index";

const mocks = vi.hoisted(() => ({
  cancelLibraryTransfer: vi.fn(),
  createLibraryTransfer: vi.fn(),
  getArchiveStatus: vi.fn(),
  getDownloadFiles: vi.fn(),
  routerGet: vi.fn(),
  routerReload: vi.fn(),
  routerReplace: vi.fn(),
  usePage: vi.fn(),
}));

vi.mock("@inertiajs/react", () => ({
  router: { get: mocks.routerGet, reload: mocks.routerReload, replace: mocks.routerReplace },
  usePage: mocks.usePage,
  Link: ({ href, children }: { href: string; children: React.ReactNode }) => <a href={href}>{children}</a>,
}));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));
vi.mock("$app/data/library", () => ({
  cancelLibraryTransfer: mocks.cancelLibraryTransfer,
  createLibraryTransfer: mocks.createLibraryTransfer,
  deletePurchasedProduct: vi.fn(),
  getLibraryDownloadFiles: mocks.getDownloadFiles,
  setPurchaseArchived: vi.fn(),
}));
vi.mock("$app/data/products", async (importOriginal) => ({
  ...(await importOriginal<typeof import("$app/data/products")>()),
  getFolderArchiveDownloadUrl: mocks.getArchiveStatus,
}));
// Filters live behind a breakpoint check that reads CSS variables happy-dom doesn't have.
vi.mock("$app/components/useIsAboveBreakpoint", () => ({ useIsAboveBreakpoint: () => true }));

beforeAll(() => {
  Object.assign(globalThis, {
    Routes: new Proxy({}, { get: (_target, name: string) => () => `/${String(name).replace(/_path$|_url$/u, "")}` }),
  });
});

afterEach(cleanup);
beforeEach(() => {
  mocks.routerGet.mockReset();
  mocks.routerReload.mockReset();
  mocks.routerReplace.mockReset();
});

const result = (id: string, name: string): Result => ({
  product: {
    name,
    creator: { name: `${name} creator`, profile_url: `https://example.com/${id}`, avatar_url: null },
    thumbnail_url: null,
    preview_images: [],
    native_type: "digital",
  },
  purchase: { id, is_archived: false, download_url: `https://example.com/d/${id}`, variants: null },
});

const defaultSearch = (): SearchParams => ({
  sort: "recently_updated",
  query: "",
  creators: [],
  bundles: [],
  show_archived_only: false,
  subscriptions_only: false,
});

const defaultProps = (): {
  results: Result[];
  pagination: { page: number; pages: number; from: number; to: number; count: number };
  creators: { id: string; name: string; count: number }[];
  bundles: { id: string; label: string }[];
  bundle_downloads: {
    id: string;
    label: string;
    download_url: string | null;
    zip_status_url: string | null;
    zip_unavailable_reason: "too_large" | "failed" | null;
    omits_granted_files: boolean;
  }[];
  archived_count: number;
  unarchived_count: number;
  bulk_download?: { max_purchases: number } | null;
  open_files_action?: boolean;
  search: SearchParams;
  can_transfer: boolean;
  pending_transfer: { to_email: string; product_name: string | null } | null;
  purchase_analytics: Record<string, unknown>;
  receipt_purchases: {
    id: string;
    email: string;
    free: boolean;
    seller_id: string;
    seller_name: string;
    permalink: string;
    has_third_party_analytics: boolean;
  }[];
} => ({
  results: [result("p1", "Alpha"), result("p2", "Beta")],
  pagination: { page: 1, pages: 3, from: 1, to: 2, count: 6 },
  creators: [
    { id: "c1", name: "Zoe", count: 3 },
    { id: "c2", name: "Ann", count: 3 },
  ],
  bundles: [{ id: "b1", label: "Bundle One" }],
  bundle_downloads: [],
  archived_count: 2,
  unarchived_count: 6,
  search: defaultSearch(),
  can_transfer: false,
  pending_transfer: null,
  purchase_analytics: {},
  receipt_purchases: [],
});

const renderPage = (props = defaultProps()) => {
  mocks.usePage.mockReturnValue({ props });
  return render(
    <DomainSettingsProvider
      value={{
        scheme: "https",
        appDomain: "app.test",
        rootDomain: "test",
        shortDomain: "short.test",
        discoverDomain: "discover.test",
        thirdPartyAnalyticsDomain: "analytics.test",
        apiDomain: "api.test",
      }}
    >
      <LoggedInUserProvider value={null}>
        <UserAgentProvider value={{ isMobile: false, locale: "en-US" }}>
          <LibraryPage />
        </UserAgentProvider>
      </LoggedInUserProvider>
    </DomainSettingsProvider>,
  );
};

const creatorCheckbox = (name: string): HTMLInputElement => {
  const input = screen.getByText(name).closest("label")?.querySelector("input");
  if (!input) throw new Error(`expected a checkbox for creator ${name}`);
  return input;
};

type OnFinish = () => void;

// router.get is a vi.fn, so its recorded options are untyped; narrow rather than assert.
const isOnFinish = (value: unknown): value is OnFinish => typeof value === "function";

const lastOnFinish = (): OnFinish => {
  const call = mocks.routerGet.mock.calls.at(-1);
  if (!call) throw new Error("expected router.get to have been called");
  const options: unknown = call[2];
  if (typeof options !== "object" || options === null || !("onFinish" in options))
    throw new Error("expected router.get options with an onFinish");
  const { onFinish } = options;
  if (!isOnFinish(onFinish)) throw new Error("expected onFinish to be a function");
  return onFinish;
};

const settleLastVisit = () => {
  lastOnFinish()();
};

const lastGetParams = (): Record<string, string> => {
  const call = mocks.routerGet.mock.calls.at(-1);
  if (!call) throw new Error("expected router.get to have been called");
  const params: unknown = call[1];
  if (typeof params !== "object" || params === null) throw new Error("expected router.get params object");
  return Object.fromEntries(Object.entries(params).map(([key, value]) => [key, String(value)]));
};

const previewImage = (id: string) => ({
  type: "image" as const,
  filetype: "png",
  id,
  url: `https://example.com/${id}.png`,
  original_url: `https://example.com/${id}-original.png`,
  thumbnail: null,
  width: 800,
  height: 600,
  native_width: 800,
  native_height: 600,
});

describe("LibraryPage", () => {
  it("opens a full-size gallery of a purchase's preview images and keeps the purchase link", () => {
    const props = defaultProps();
    props.results = props.results.map((r, i) =>
      i === 0 ? { ...r, product: { ...r.product, preview_images: [previewImage("a"), previewImage("b")] } } : r,
    );
    renderPage(props);

    expect(screen.queryByRole("button", { name: /images? for Beta$/u })).toBeNull();
    const trigger = screen.getByRole("button", { name: "View 2 images for Alpha" });
    expect(screen.getByRole("link", { name: "Alpha" }).getAttribute("href")).toBe("https://example.com/d/p1");

    fireEvent.click(trigger);
    const dialog = screen.getByRole("dialog");
    expect(dialog.querySelectorAll('[role="tabpanel"]')).toHaveLength(2);
    fireEvent.click(screen.getByRole("tab", { name: "Show cover 2" }));
    expect(screen.getByRole("tab", { name: "Show cover 2" }).getAttribute("aria-selected")).toBe("true");
    expect(screen.getByRole("button", { name: "Close" })).toBeTruthy();

    fireEvent.keyDown(dialog, { key: "Escape" });
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("returns keyboard focus to the card's gallery button when the gallery closes", async () => {
    const props = defaultProps();
    props.results = props.results.map((r, i) =>
      i === 0 ? { ...r, product: { ...r.product, preview_images: [previewImage("a"), previewImage("b")] } } : r,
    );
    renderPage(props);

    const trigger = screen.getByRole("button", { name: "View 2 images for Alpha" });
    trigger.focus();
    fireEvent.click(trigger);
    fireEvent.keyDown(screen.getByRole("dialog"), { key: "Escape" });

    await waitFor(() => expect(document.activeElement).toBe(trigger));
  });

  it("renders the server-supplied page verbatim, without re-slicing", () => {
    const props = defaultProps();
    // A page-2-shaped payload: the counts say there are 6 products, but only these two were
    // sent. The old client sliced a full in-memory array; the new one must trust the server.
    props.pagination = { page: 2, pages: 3, from: 3, to: 4, count: 6 };
    renderPage(props);

    expect(screen.getByText("Alpha")).toBeTruthy();
    expect(screen.getByText("Beta")).toBeTruthy();
    expect(screen.getByText("Showing 3-4 of 6 products")).toBeTruthy();
    expect(mocks.routerGet).not.toHaveBeenCalled();
  });

  it("navigates with the sort param when the sort select changes", () => {
    renderPage();

    fireEvent.change(screen.getByLabelText("Sort by"), { target: { value: "purchase_date" } });

    expect(mocks.routerGet).toHaveBeenCalledTimes(1);
    expect(mocks.routerGet).toHaveBeenCalledWith(
      "/library",
      { sort: "purchase_date" },
      expect.objectContaining({ preserveState: true, preserveScroll: true }),
    );
  });

  it("navigates with the query param when a search is committed with Enter", () => {
    renderPage();

    const input = screen.getByPlaceholderText("Search products");
    fireEvent.change(input, { target: { value: "guitar" } });
    expect(mocks.routerGet).not.toHaveBeenCalled();

    fireEvent.keyDown(input, { key: "Enter" });
    expect(lastGetParams()).toEqual({ sort: "recently_updated", query: "guitar" });
  });

  it("adds a creator to the comma-separated creators param", () => {
    const props = defaultProps();
    props.search.creators = ["c1"];
    renderPage(props);

    const annLabel = screen.getByText("Ann").closest("label");
    if (!annLabel) throw new Error("expected a label for creator Ann");
    fireEvent.click(annLabel.querySelector("input") ?? annLabel);

    // Same URL vocabulary the old client wrote to the address bar, so bookmarks keep working.
    expect(lastGetParams()).toEqual({ sort: "recently_updated", creators: "c1,c2" });
  });

  it("composes creator selections made before the server echoes the first one back", () => {
    renderPage();

    // No props arrive between the two clicks: the second must build on the first, and the
    // first checkbox must stay checked while its request is in flight.
    fireEvent.click(creatorCheckbox("Ann"));
    fireEvent.click(creatorCheckbox("Zoe"));

    expect(lastGetParams()).toEqual({ sort: "recently_updated", creators: "c2,c1" });
    expect(creatorCheckbox("Ann").checked).toBe(true);
  });

  it("unchecks a creator selected optimistically when it is clicked again", () => {
    renderPage();

    fireEvent.click(creatorCheckbox("Zoe"));
    expect(creatorCheckbox("Zoe").checked).toBe(true);

    fireEvent.click(creatorCheckbox("Zoe"));
    expect(creatorCheckbox("Zoe").checked).toBe(false);
    expect(lastGetParams()).toEqual({ sort: "recently_updated" });
  });

  it("hands the filter controls back to the server's props once the visit settles", () => {
    renderPage();

    fireEvent.click(creatorCheckbox("Zoe"));
    expect(creatorCheckbox("Zoe").checked).toBe(true);

    // The server ignored the id, so its echoed props win over the optimistic tick.
    act(() => settleLastVisit());
    expect(creatorCheckbox("Zoe").checked).toBe(false);
  });

  it("releases the optimistic filter state when an archive reload displaces the visit", () => {
    renderPage();

    fireEvent.click(creatorCheckbox("Zoe"));
    expect(creatorCheckbox("Zoe").checked).toBe(true);

    // router.reload() from an archive/delete interrupts the filter visit and echoes the old
    // search, so the only settle signal is this one — the checkbox must not stay stranded.
    act(() => settleLastVisit());
    expect(creatorCheckbox("Zoe").checked).toBe(false);
  });

  it("hides the archived-purchases banner as soon as the archived filter is clicked", () => {
    renderPage();

    expect(screen.getByText(/You have 2 archived purchases/u).closest("[role=status]")).not.toBeNull();

    const archivedLabel = screen.getByText("Show archived only").closest("label");
    if (!archivedLabel) throw new Error("expected the archived filter label");
    fireEvent.click(archivedLabel.querySelector("input") ?? archivedLabel);

    // The banner invites you into the archive, so it must not survive alongside a ticked
    // "Show archived only" while the request is in flight.
    expect(screen.queryByText(/You have 2 archived purchases/u)).toBeNull();
  });

  it("keeps the newer click's params when a superseded visit settles", () => {
    renderPage();

    fireEvent.click(creatorCheckbox("Ann"));
    const supersededVisit = lastOnFinish();
    fireEvent.click(creatorCheckbox("Zoe"));

    // Inertia fires onFinish for the visit the second click interrupted; honouring it would
    // discard Ann and put us back at the bug.
    act(() => supersededVisit());
    expect(creatorCheckbox("Ann").checked).toBe(true);

    fireEvent.click(creatorCheckbox("Zoe"));
    expect(lastGetParams()).toEqual({ sort: "recently_updated", creators: "c2" });
  });

  it("preserves bundle and archived params and omits empty ones when toggling a filter", () => {
    const props = defaultProps();
    props.search.bundles = ["b1"];
    renderPage(props);

    const archivedLabel = screen.getByText("Show archived only").closest("label");
    if (!archivedLabel) throw new Error("expected the archived filter label");
    fireEvent.click(archivedLabel.querySelector("input") ?? archivedLabel);

    expect(lastGetParams()).toEqual({ sort: "recently_updated", bundles: "b1", show_archived_only: "true" });
  });

  it("carries the subscriptions filter through a later filter change", () => {
    const props = defaultProps();
    props.search.subscriptions_only = true;
    renderPage(props);

    fireEvent.change(screen.getByLabelText("Sort by"), { target: { value: "purchase_date" } });

    expect(lastGetParams()).toEqual({ sort: "purchase_date", subscriptions_only: "true" });
  });

  it("emits the page param on pagination and resets it when filters change", () => {
    renderPage();

    fireEvent.click(screen.getByRole("button", { name: "2" }));
    expect(mocks.routerGet).toHaveBeenCalledWith(
      "/library",
      { sort: "recently_updated", page: "2" },
      // Paging scrolls to the top; a filter change keeps the buyer's scroll position.
      expect.objectContaining({ preserveState: true, preserveScroll: false }),
    );

    // A filter change navigates without a page param, i.e. back to page 1.
    fireEvent.change(screen.getByLabelText("Sort by"), { target: { value: "purchase_date" } });
    expect(lastGetParams()).toEqual({ sort: "purchase_date" });
  });

  it("renders a bundle Download all link when the selected bundle archive is ready", () => {
    const props = defaultProps();
    props.bundle_downloads = [
      {
        id: "b1",
        label: "Bundle One",
        download_url: "/d/bundle-token/download_archive",
        zip_status_url: null,
        zip_unavailable_reason: null,
        omits_granted_files: false,
      },
    ];
    renderPage(props);

    expect(screen.getByText(/Download everything included in/u).textContent).toContain(
      "Download everything included in",
    );
    const link = screen.getByRole("link", { name: /Download all/u });
    expect(link.getAttribute("href")).toBe("/d/bundle-token/download_archive");
  });

  it("builds the bundle ZIP on click and shows it in the download tray, promising an email for a large one", async () => {
    mocks.getArchiveStatus.mockResolvedValue({ url: null, status: "preparing", progress: 0.4, email: true });
    const props = defaultProps();
    props.bundle_downloads = [
      {
        id: "b1",
        label: "Bundle One",
        download_url: null,
        zip_status_url: "/zip/bundle-token.json",
        zip_unavailable_reason: null,
        omits_granted_files: false,
      },
    ];
    renderPage(props);

    fireEvent.click(screen.getByRole("button", { name: /Download all/u }));

    const card = await screen.findByRole("group", { name: "Bundle One.zip" });
    await waitFor(() => expect(card.textContent).toContain("40%"));
    expect(card.textContent).toContain("We'll also email you a link when it's ready.");
    expect(mocks.getArchiveStatus).toHaveBeenCalledWith("/zip/bundle-token.json", expect.any(AbortSignal));
  });

  it("explains a ZIP that is too large instead of dropping the block or promising a ZIP", () => {
    const props = defaultProps();
    props.bundle_downloads = [
      {
        id: "b1",
        label: "Bundle One",
        download_url: null,
        zip_status_url: null,
        zip_unavailable_reason: "too_large",
        omits_granted_files: false,
      },
    ];
    renderPage(props);

    expect(screen.getByText(/too large to download as one ZIP file/u)).toBeTruthy();
    expect(screen.queryByRole("button", { name: /Download all/u })).toBeNull();
    expect(screen.queryByRole("link", { name: /Download all/u })).toBeNull();
  });

  it("explains a ZIP that could not be prepared", () => {
    const props = defaultProps();
    props.bundle_downloads = [
      {
        id: "b1",
        label: "Bundle One",
        download_url: null,
        zip_status_url: null,
        zip_unavailable_reason: "failed",
        omits_granted_files: false,
      },
    ];
    renderPage(props);

    expect(screen.getByText(/We could not prepare a ZIP file for/u)).toBeTruthy();
    expect(screen.queryByRole("button", { name: /Download all/u })).toBeNull();
  });

  it("keeps the Download all link and says some files are only on the products", () => {
    const props = defaultProps();
    props.bundle_downloads = [
      {
        id: "b1",
        label: "Bundle One",
        download_url: "/d/bundle-token/download_archive",
        zip_status_url: null,
        zip_unavailable_reason: null,
        omits_granted_files: true,
      },
    ];
    renderPage(props);

    expect(screen.getByText(/Some files are only available from the products below/u)).toBeTruthy();
    expect(screen.queryByText(/Download everything included in/u)).toBeNull();
    expect(screen.getByRole("link", { name: /Download all/u }).getAttribute("href")).toBe(
      "/d/bundle-token/download_archive",
    );
  });
});

describe("Subscriptions tab", () => {
  const subscriptionsProps = () => {
    const props = defaultProps();
    props.search.subscriptions_only = true;
    props.bundles = [];
    return props;
  };

  const emptyPagination = { page: 1, pages: 1, from: 0, to: 0, count: 0 };

  it("shows a single subscriptions empty state when the buyer has no active subscriptions", () => {
    const props = subscriptionsProps();
    props.results = [];
    props.pagination = emptyPagination;
    props.archived_count = 0;
    props.unarchived_count = 0;
    renderPage(props);

    expect(screen.getAllByRole("heading", { level: 2 }).map((heading) => heading.textContent)).toEqual([
      "You don't have any active subscriptions.",
    ]);
    expect(screen.queryByText(/haven't bought anything/u)).toBeNull();
    expect(screen.queryByText(/renew/iu)).toBeNull();
  });

  it("keeps a search with no matches distinct from having no subscriptions", () => {
    const props = subscriptionsProps();
    props.results = [];
    props.pagination = emptyPagination;
    props.archived_count = 0;
    props.unarchived_count = 3;
    props.search.query = "nothing matches";
    renderPage(props);

    expect(screen.getByText("No products found")).toBeTruthy();
    expect(screen.queryByText(/active (subscriptions|memberships)/u)).toBeNull();
    expect(screen.queryAllByRole("heading", { level: 2 })).toEqual([]);
  });

  const subscriptionResult = (id: string, name: string, status_label: string): Result => {
    const card = result(id, name);
    card.purchase.subscription = {
      status_label,
      manage_label: "Manage membership",
      manage_url: `/subscriptions/${id}/manage`,
    };
    return card;
  };

  it("shows each subscription's status and a Manage link instead of the Library archive and remove menu", () => {
    const props = subscriptionsProps();
    props.results = [
      subscriptionResult("p1", "Alpha", "Renews on Nov 20, 2026"),
      subscriptionResult("p2", "Beta", "Installment plan · 1 of 3 paid · Next payment on Nov 20, 2026"),
    ];
    renderPage(props);

    expect(screen.getByText("Renews on Nov 20, 2026")).toBeTruthy();
    expect(screen.getByText("Installment plan · 1 of 3 paid · Next payment on Nov 20, 2026")).toBeTruthy();
    expect(screen.getByRole("link", { name: "Manage membership for Alpha" }).getAttribute("href")).toBe(
      "/subscriptions/p1/manage",
    );
    expect(screen.getByRole("link", { name: "Manage membership for Beta" }).getAttribute("href")).toBe(
      "/subscriptions/p2/manage",
    );
    expect(screen.queryByRole("button", { name: "Open product action menu" })).toBeNull();
  });

  it("keeps Manage reachable for a subscription card without a download page", () => {
    const props = subscriptionsProps();
    const card = subscriptionResult("p1", "Alpha", "Cancelled · Access until Nov 20, 2026");
    card.purchase.download_url = null;
    props.results = [card];
    renderPage(props);

    expect(screen.queryByRole("link", { name: "Alpha" })).toBeNull();
    expect(screen.getByRole("link", { name: "Manage membership for Alpha" }).getAttribute("href")).toBe(
      "/subscriptions/p1/manage",
    );
  });

  it("offers no Manage link or Library menu for a subscription that can no longer be managed", () => {
    const props = subscriptionsProps();
    const card = subscriptionResult("p1", "Alpha", "Installment plan · Paid in full");
    card.purchase.subscription = {
      status_label: "Installment plan · Paid in full",
      manage_label: "Manage installment plan",
      manage_url: null,
    };
    props.results = [card];
    renderPage(props);

    expect(screen.getByText("Installment plan · Paid in full")).toBeTruthy();
    expect(screen.getByRole("link", { name: "Alpha" }).getAttribute("href")).toBe("https://example.com/d/p1");
    expect(screen.queryByText(/^Manage /u)).toBeNull();
    expect(screen.queryByRole("button", { name: "Open product action menu" })).toBeNull();
    // No empty, bordered action cell beside the creator byline.
    expect(screen.getByText("Alpha creator").closest("footer")?.children).toHaveLength(1);
  });

  it("keeps the archive and remove menu on Purchases cards", () => {
    renderPage();

    expect(screen.getAllByRole("button", { name: "Open product action menu" })).toHaveLength(2);
    expect(screen.queryByRole("link", { name: /^Manage (membership|installment plan) for /u })).toBeNull();
  });
});

describe("removal copy", () => {
  it("offers removal rather than permanent deletion, and says the card can come back", () => {
    renderPage();

    const card = screen.getAllByRole("button", { name: "Open product action menu" })[0];
    if (!card) throw new Error("expected a product card menu");
    fireEvent.click(card);

    fireEvent.click(screen.getByText("Remove from library"));

    expect(screen.getByText(/from your library\?/u)).toBeTruthy();
    expect(screen.getByText(/our support team can put the card back/u)).toBeTruthy();
    // `is_deleted_by_buyer` is reversible, so copy claiming otherwise is the defect
    // (gumroad-private#1762).
    expect(screen.queryByText(/permanently/iu)).toBeNull();
    expect(screen.queryByText(/cannot be undone/iu)).toBeNull();
  });
});

describe("receipt alert", () => {
  const receiptPurchase = (id: string, free: boolean) => ({
    id,
    email: "buyer@example.com",
    free,
    seller_id: "seller-1",
    seller_name: "Ana",
    permalink: id,
    has_third_party_analytics: false,
  });

  beforeEach(() => {
    window.history.replaceState(null, "", "/library?purchase_id[]=r1&purchase_id[]=r2");
    vi.mocked(showAlert).mockClear();
  });
  afterEach(() => window.history.replaceState(null, "", "/"));

  it("says the buyer signed up with the seller for free when every purchase is free", () => {
    renderPage({ ...defaultProps(), receipt_purchases: [receiptPurchase("r1", true), receiptPurchase("r2", true)] });

    expect(showAlert).toHaveBeenCalledWith(
      "You signed up with Ana for free. We emailed the details to buyer@example.com.",
      "success",
    );
  });

  it("keeps the receipt sentence when any purchase is paid", () => {
    renderPage({ ...defaultProps(), receipt_purchases: [receiptPurchase("r1", true), receiptPurchase("r2", false)] });

    expect(showAlert).toHaveBeenCalledWith(
      "Your purchase was successful! We sent a receipt to buyer@example.com.",
      "success",
    );
  });
});

describe("open files action", () => {
  const confirmation = "Your purchase was successful! We sent a receipt to buyer@example.com.";
  const props = () => ({
    ...defaultProps(),
    open_files_action: true,
    receipt_purchases: [
      {
        id: "r1",
        email: "buyer@example.com",
        free: false,
        seller_id: "seller-1",
        seller_name: "Ana",
        permalink: "r1",
        has_third_party_analytics: false,
      },
    ],
  });
  const links = () =>
    screen.getAllByRole("link").map((link) => [link.getAttribute("aria-label"), link.getAttribute("href")]);

  beforeEach(() => {
    window.history.replaceState(null, "", "/library?purchase_id=r1");
    vi.mocked(showAlert).mockClear();
  });
  afterEach(() => window.history.replaceState(null, "", "/"));

  it("shows the action on cards with a URL and leaves the links as they were", () => {
    const withoutUrl = result("p3", "Gamma");
    withoutUrl.purchase.download_url = null;
    const results = [...defaultProps().results, withoutUrl];

    renderPage({ ...props(), open_files_action: false, results });
    const linksBefore = links();
    expect(screen.queryByText("Open")).toBeNull();
    cleanup();

    renderPage({ ...props(), results });
    expect(links()).toEqual(linksBefore);
    expect(screen.getByRole("link", { name: "Alpha" }).getAttribute("href")).toBe("https://example.com/d/p1");
    expect(screen.queryByRole("button", { name: "Open" })).toBeNull();
    expect(
      screen.getAllByText("Open").map((action) => action.closest("article")?.querySelector("h3")?.textContent),
    ).toEqual(["Alpha", "Beta"]);
  });

  it("keeps the confirmation through a filter change until the buyer closes it", () => {
    renderPage(props());

    expect(showAlert).not.toHaveBeenCalled();
    expect(screen.getByText(confirmation).closest("[role=status]")).toBeTruthy();

    // The server sends no receipt purchases once purchase_id is gone from the URL.
    mocks.usePage.mockReturnValue({ props: { ...props(), receipt_purchases: [], results: [result("p4", "Delta")] } });
    fireEvent.click(creatorCheckbox("Ann"));
    expect(screen.getByRole("link", { name: "Delta" })).toBeTruthy();
    expect(screen.getByText(confirmation)).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "Close" }));
    expect(screen.queryByText(confirmation)).toBeNull();
  });

  it("keeps the toast without the flag", () => {
    renderPage({ ...props(), open_files_action: false });

    expect(showAlert).toHaveBeenCalledWith(confirmation, "success");
    expect(screen.queryByText(confirmation)).toBeNull();
  });
});

describe("transfers", () => {
  beforeEach(() => {
    mocks.createLibraryTransfer.mockReset().mockResolvedValue(undefined);
    mocks.cancelLibraryTransfer.mockReset().mockResolvedValue(undefined);
    vi.mocked(showAlert).mockClear();
  });

  const transferProps = () => ({ ...defaultProps(), can_transfer: true });

  const openMenu = () => {
    const trigger = screen.getAllByRole("button", { name: "Open product action menu" })[0];
    if (!trigger) throw new Error("expected a product card menu");
    fireEvent.click(trigger);
    return trigger;
  };
  const menuItems = () => screen.getAllByRole("menuitem").map((item) => item.textContent);

  const openModal = () => {
    const trigger = openMenu();
    fireEvent.click(screen.getByRole("menuitem", { name: "Transfer" }));
    return trigger;
  };
  const emailField = () => screen.getByLabelText("Recipient's email");
  const submit = (email: string) => {
    fireEvent.change(emailField(), { target: { value: email } });
    fireEvent.click(screen.getByRole("button", { name: "Send transfer" }));
  };

  it("offers Transfer between Archive and Remove only when the buyer can transfer", () => {
    renderPage();
    openMenu();
    expect(menuItems()).toEqual(["Archive", "Remove from library"]);
    cleanup();

    renderPage(transferProps());
    openMenu();
    expect(menuItems()).toEqual(["Archive", "Transfer", "Remove from library"]);
  });

  it("shows only Transfer on Subscriptions cards, and no menu on billing-only rows", () => {
    const props = transferProps();
    props.search.subscriptions_only = true;
    const subscription = { status_label: "Renews soon", manage_label: "Manage membership", manage_url: null };
    props.results = [result("p1", "Alpha"), result("subscription:s1", "Beta")].map((card) => ({
      ...card,
      purchase: { ...card.purchase, subscription },
    }));
    renderPage(props);

    expect(screen.getAllByRole("button", { name: "Open product action menu" })).toHaveLength(1);
    openMenu();
    expect(menuItems()).toEqual(["Transfer"]);
  });

  it("sends one product, then closes the modal and reloads", async () => {
    renderPage(transferProps());
    openModal();
    submit("friend@example.com");

    await waitFor(() => expect(mocks.routerReload).toHaveBeenCalledTimes(1));
    expect(mocks.createLibraryTransfer).toHaveBeenCalledWith({ to_email: "friend@example.com", purchase_id: "p1" });
    expect(showAlert).toHaveBeenCalledWith(
      "Transfer sent. We emailed friend@example.com a link to accept it.",
      "success",
    );
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("sends the whole Library", async () => {
    renderPage(transferProps());
    openModal();
    fireEvent.click(screen.getByLabelText("Everything in my Library"));
    submit("friend@example.com");

    await waitFor(() =>
      expect(mocks.createLibraryTransfer).toHaveBeenCalledWith({ to_email: "friend@example.com", everything: true }),
    );
  });

  it("disables sending while the request runs", async () => {
    let finish = () => {};
    mocks.createLibraryTransfer.mockReturnValue(new Promise<void>((resolve) => (finish = resolve)));
    renderPage(transferProps());
    openModal();
    submit("friend@example.com");

    expect(screen.getByRole("button", { name: "Sending..." }).hasAttribute("disabled")).toBe(true);
    fireEvent.keyDown(screen.getByRole("dialog"), { key: "Escape" });
    expect(screen.getByRole("dialog")).toBeTruthy();

    finish();
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
  });

  it("keeps the modal open with the server's reason when a product can't move", async () => {
    mocks.createLibraryTransfer.mockRejectedValue(new ResponseError("This product can't be transferred."));
    renderPage(transferProps());
    openModal();
    submit("friend@example.com");

    const error = await screen.findByRole("alert");
    expect(error.textContent).toBe("This product can't be transferred.");
    expect(emailField().getAttribute("aria-describedby")).toBe(error.id);
    expect(screen.getByRole("button", { name: "Send transfer" }).hasAttribute("disabled")).toBe(false);
    expect(showAlert).not.toHaveBeenCalled();
    expect(mocks.routerReload).not.toHaveBeenCalled();
  });

  it("focuses the email field, and returns focus to the card's menu on close", async () => {
    renderPage(transferProps());
    const trigger = openModal();
    // Outlast the closing menu, which restores focus in a timeout.
    await act(() => new Promise((resolve) => setTimeout(resolve, 20)));
    expect(document.activeElement).toBe(emailField());

    fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
    await waitFor(() => expect(document.activeElement).toBe(trigger));
  });

  it("says a new transfer replaces the pending one", () => {
    renderPage({ ...transferProps(), pending_transfer: { to_email: "old@example.com", product_name: "Beta" } });
    openModal();

    expect(screen.getByText("This replaces your pending transfer to old@example.com.")).toBeTruthy();
  });

  it("shows the pending transfer in an empty Library and cancels it", async () => {
    renderPage({
      ...transferProps(),
      results: [],
      archived_count: 0,
      unarchived_count: 0,
      pending_transfer: { to_email: "friend@example.com", product_name: null },
    });
    expect(
      screen.getByText(/Your transfer of everything in your Library to friend@example.com is waiting/u),
    ).toBeTruthy();

    const button = screen.getByRole("button", { name: "Cancel transfer" });
    fireEvent.click(button);
    expect(button.hasAttribute("disabled")).toBe(true);

    await waitFor(() => expect(mocks.routerReload).toHaveBeenCalledTimes(1));
    expect(mocks.cancelLibraryTransfer).toHaveBeenCalledTimes(1);
    expect(showAlert).toHaveBeenCalledWith("Transfer cancelled.", "success");
  });

  it("names the product in the pending transfer and lets a failed cancel be retried", async () => {
    mocks.cancelLibraryTransfer.mockRejectedValue(new ResponseError());
    renderPage({ ...transferProps(), pending_transfer: { to_email: "friend@example.com", product_name: "Beta" } });
    expect(screen.getByText(/Your transfer of Beta to friend@example.com is waiting/u)).toBeTruthy();

    const button = screen.getByRole("button", { name: "Cancel transfer" });
    fireEvent.click(button);

    await waitFor(() => expect(showAlert).toHaveBeenCalledWith("Something went wrong.", "error"));
    expect(button.hasAttribute("disabled")).toBe(false);
    expect(mocks.routerReload).not.toHaveBeenCalled();
  });
});

describe("bulk download", () => {
  const props = () => ({
    ...defaultProps(),
    results: [result("one", "Castle"), result("two", "Dragon")],
    bulk_download: { max_purchases: 100 },
  });
  const frames = () => [...document.querySelectorAll("iframe")].map((frame) => frame.getAttribute("src"));

  afterEach(() => {
    vi.useRealTimers();
    document.querySelectorAll("iframe").forEach((frame) => frame.remove());
  });

  it("offers no selection without the flag", () => {
    renderPage({ ...props(), bulk_download: null });

    expect(screen.queryByRole("checkbox", { name: "Select Castle" })).toBeNull();
    expect(screen.queryByRole("button", { name: "Select all on this page" })).toBeNull();
  });

  it("starts the selected purchases' files one at a time and names the ones it skipped", async () => {
    vi.useFakeTimers();
    mocks.getDownloadFiles.mockResolvedValue({ files: [{ url: "/r/a" }, { url: "/r/b" }], skipped: ["Dragon"] });
    renderPage(props());

    fireEvent.click(screen.getByRole("button", { name: "Select all on this page" }));
    expect(screen.getByText("2 products selected")).toBeTruthy();
    await act(async () => {
      fireEvent.click(screen.getByRole("button", { name: "Download files" }));
      await Promise.resolve();
    });

    expect(mocks.getDownloadFiles).toHaveBeenCalledWith(["one", "two"]);
    expect(frames()).toEqual(["/r/a"]);
    expect(screen.getByText(/Open each product to check its files: Dragon/u)).toBeTruthy();
    act(() => void vi.advanceTimersByTime(1000));
    expect(frames()).toEqual(["/r/a", "/r/b"]);
  });

  it("stops starting files when asked", async () => {
    vi.useFakeTimers();
    mocks.getDownloadFiles.mockResolvedValue({ files: [{ url: "/r/a" }, { url: "/r/b" }], skipped: [] });
    renderPage(props());

    fireEvent.click(screen.getByRole("checkbox", { name: "Select Castle" }));
    await act(async () => {
      fireEvent.click(screen.getByRole("button", { name: "Download files" }));
      await Promise.resolve();
    });
    fireEvent.click(screen.getByRole("button", { name: "Stop" }));
    act(() => void vi.advanceTimersByTime(5000));

    expect(frames()).toEqual(["/r/a"]);
  });

  it("says so when nothing can be downloaded, and allows another try", async () => {
    mocks.getDownloadFiles.mockResolvedValue({ files: [], skipped: [] });
    renderPage(props());

    fireEvent.click(screen.getByRole("checkbox", { name: "Select Castle" }));
    fireEvent.click(screen.getByRole("button", { name: "Download files" }));

    await waitFor(() =>
      expect(showAlert).toHaveBeenCalledWith("There are no files to download. Reload the page and try again.", "error"),
    );
    await waitFor(() =>
      expect(screen.getByRole("button", { name: "Download files" })).toHaveProperty("disabled", false),
    );
    expect(frames()).toEqual([]);
  });

  it("refuses a selection over the limit", () => {
    renderPage({ ...props(), bulk_download: { max_purchases: 1 } });

    fireEvent.click(screen.getByRole("button", { name: "Select all on this page" }));

    expect(screen.getByRole("button", { name: "Download files" })).toHaveProperty("disabled", true);
    expect(screen.getByRole("alert").textContent).toBe(
      "You can download up to 1 products at a time. Unselect some to continue.",
    );
  });
});
