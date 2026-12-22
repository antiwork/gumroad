// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";

import { CurrentSellerProvider, type CurrentSeller } from "$app/components/CurrentSeller";
import { DomainSettingsProvider } from "$app/components/DomainSettings";
import { Layout } from "$app/components/ProductEdit/Layout";
import { ShareTab } from "$app/components/ProductEdit/ShareTab";
import { type FileEntry, ProductEditContext, type Product, type Waitlist } from "$app/components/ProductEdit/state";
import { showAlert } from "$app/components/server-components/Alert";

const matchHandle = vi.hoisted(() => ({ current: "product" }));
const navigate = vi.hoisted(() => vi.fn());
vi.mock("react-router-dom", () => ({
  Link: ({ to, children, onClick }: { to: string; children?: React.ReactNode; onClick?: React.MouseEventHandler }) => (
    <a href={to} onClick={onClick}>
      {children}
    </a>
  ),
  useMatches: () => [{ handle: matchHandle.current }],
  useNavigate: () => navigate,
  useLocation: () => ({ state: null }),
  useNavigationType: () => "POP",
  useBlocker: () => ({ state: "unblocked" }),
  NavigationType: { Pop: "POP", Push: "PUSH" },
}));

vi.mock("$app/components/Preview", () => ({ Preview: () => null }));
vi.mock("$app/components/PreviewSidebar", () => ({
  PreviewChrome: () => null,
  PreviewSidebar: ({ children }: { children?: React.ReactNode }) => <aside>{children}</aside>,
  WithPreviewSidebar: ({ children }: { children?: React.ReactNode }) => <div>{children}</div>,
}));
vi.mock("$app/components/RichTextEditor", () => ({ useImageUploadSettings: () => null }));
vi.mock("$app/components/SubtitleList/Row", () => ({ SubtitleFile: () => null }));
vi.mock("$app/components/WithTooltip", () => ({
  WithTooltip: ({ children }: { children?: React.ReactNode }) => <span>{children}</span>,
}));
const setProductPublished = vi.hoisted(() => vi.fn());
vi.mock("$app/data/publish_product", () => ({ setProductPublished }));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));
vi.mock("$app/components/ProductEdit/ProductPreview", () => ({ ProductPreview: () => null }));
vi.mock("$app/components/ShareButtons", () => ({
  ShareButtons: ({ children }: { children?: React.ReactNode }) => <div data-testid="share-buttons">{children}</div>,
}));
vi.mock("$app/components/ProductEdit/ShareTab/ProfileSectionsEditor", () => ({
  ProfileSectionsEditor: () => <div data-testid="profile-sections" />,
}));
vi.mock("$app/components/ProductEdit/ShareTab/TaxonomyEditor", () => ({
  TaxonomyEditor: () => <div data-testid="taxonomy-editor" />,
}));
vi.mock("$app/components/ProductEdit/ShareTab/TaxonomyAttributesEditor", () => ({
  TaxonomyAttributesEditor: () => null,
}));
vi.mock("$app/components/ProductEdit/ShareTab/TagSelector", () => ({ TagSelector: () => null }));
vi.mock("$app/components/ProductEdit/ShareTab/WaitlistCard", () => ({
  WaitlistCard: () => <div data-testid="waitlist-card" />,
}));
vi.mock("$app/components/ProductEdit/ShareTab/ShareYourLaunchCard", () => ({
  ShareYourLaunchCard: () => <div data-testid="launch-card" />,
}));
vi.mock("$app/components/ProductEdit/ShareTab/CartRecoveryCard", () => ({
  CartRecoveryCard: () => <div data-testid="cart-recovery-card" />,
}));
vi.mock("$app/components/ProductEdit/ShareTab/LandingPageEditor", () => ({ LandingPageEditor: () => null }));

beforeAll(() => {
  const url = (path: string) => () => path;
  Object.assign(globalThis, {
    Routes: {
      custom_domain_coffee_url: url("/coffee"),
      edit_link_path: url("/products/product-permalink/edit"),
      new_email_path: url("/emails/new"),
      settings_payments_path: url("/settings/payments"),
      short_link_url: url("/l/product-permalink"),
      discover_url: url("https://discover.test.gumroad.com/"),
    },
  });
});

afterEach(() => {
  cleanup();
  product.files = [];
  product.is_published = false;
  product.native_type = "digital";
  product.publish_schedule = null;
  product.can_create_publish_schedule = false;
  matchHandle.current = "product";
  navigate.mockClear();
  vi.unstubAllGlobals();
});

const minor: CurrentSeller = {
  id: "1",
  email: "seller@example.com",
  name: "Seller",
  subdomain: "seller",
  avatarUrl: "",
  isBuyer: false,
  timeZone: { name: "UTC", offset: 0 },
  has_published_products: false,
  can_publish_products: true,
  publishBlockedReason: null,
  noPayoutRailInComplianceCountry: false,
  legalGuardianRequirementMet: false,
  legalGuardianUnsupported: false,
  isNameInvalidForEmailDelivery: false,
  profileBackgroundColor: "#ffffff",
  profileHighlightColor: "#000000",
  profileFont: "ABC Favorit",
};

const product: Product = {
  name: "Test product",
  description: "",
  custom_permalink: null,
  price_cents: 100,
  suggested_price_cents: null,
  customizable_price: false,
  eligible_for_installment_plans: false,
  allow_installment_plan: false,
  installment_plan: null,
  custom_button_text_option: null,
  custom_summary: null,
  custom_html: null,
  custom_view_content_button_text: null,
  custom_view_content_button_text_max_length: 20,
  custom_receipt_text: null,
  custom_receipt_text_max_length: 1_000,
  custom_failed_payment_text: null,
  custom_failed_payment_text_max_length: 500,
  receipt_upsell: { enabled: false, product_id: null, text: null, text_max_length: 200, options: [] },
  custom_attributes: [],
  taxonomy_attribute_values: {},
  inferred_taxonomy_attribute_values: {},
  file_attributes: [],
  max_purchase_count: null,
  quantity_enabled: false,
  can_enable_quantity: true,
  should_show_sales_count: false,
  hide_sold_out_variants: false,
  waitlist_enabled: false,
  exclude_from_search: false,
  is_epublication: false,
  product_refund_policy_enabled: false,
  refund_policy: {
    allowed_refund_periods_in_days: [],
    max_refund_period_in_days: 30,
    fine_print_enabled: false,
    refund_approval_required: false,
    fine_print: null,
    title: "",
  },
  is_published: false,
  first_published_at: null,
  free_trial_enabled: false,
  free_trial_duration_amount: null,
  free_trial_duration_unit: null,
  should_include_last_post: false,
  should_show_all_posts: false,
  block_access_after_membership_cancellation: false,
  duration_in_months: null,
  subscription_duration: null,
  integrations: { discord: null, circle: null, google_calendar: null },
  covers: [],
  availabilities: [],
  section_ids: [],
  taxonomy_id: null,
  tags: [],
  display_product_reviews: false,
  is_adult: false,
  discover_fee_per_thousand: 0,
  shipping_destinations: [],
  shipping_excluded_country_codes: [],
  custom_domain: "",
  collaborating_user: null,
  native_type: "digital",
  files: [],
  rich_content: [],
  variants: [],
  has_same_rich_content_for_all_variants: false,
  is_multiseat_license: false,
  call_limitation_info: null,
  require_shipping: false,
  cancellation_discount: null,
  default_offer_code: null,
  public_files: [],
  community_chat_enabled: false,
};

const renderLayout = (
  currentSeller: CurrentSeller,
  {
    saveBlocked = false,
    updateProduct = vi.fn(),
    setDiscoverEligibility = vi.fn(),
    webAppUploading = false,
    autoMarketingEnabled = false,
    waitlist = null,
    children = <Layout>Body</Layout>,
  }: {
    saveBlocked?: boolean;
    updateProduct?: (update: Partial<Product> | ((product: Product) => void)) => void;
    setDiscoverEligibility?: (eligibility: {
      isListedOnDiscover: boolean;
      discoverReasons: Record<string, boolean> | undefined;
    }) => void;
    webAppUploading?: boolean;
    autoMarketingEnabled?: boolean;
    waitlist?: Waitlist | null;
    children?: React.ReactNode;
  } = {},
) =>
  render(
    <DomainSettingsProvider
      value={{
        scheme: "https",
        appDomain: "app.test.gumroad.com",
        rootDomain: "test.gumroad.com",
        shortDomain: "test.gumroad.com",
        discoverDomain: "discover.test.gumroad.com",
        thirdPartyAnalyticsDomain: "test.gumroad.com",
        apiDomain: "api.test.gumroad.com",
      }}
    >
      <CurrentSellerProvider value={currentSeller}>
        <ProductEditContext.Provider
          value={{
            id: "product-id",
            product,
            uniquePermalink: "product-permalink",
            updateProduct,
            thumbnail: null,
            setThumbnail: vi.fn(),
            refundPolicies: [],
            currencyType: "usd",
            setCurrencyType: vi.fn(),
            isListedOnDiscover: false,
            setDiscoverEligibility,
            canCloseMembershipTiers: false,
            isPhysical: false,
            profileSections: [],
            taxonomies: [],
            taxonomyAttributes: [],
            earliestMembershipPriceChangeDate: new Date("2026-08-10T00:00:00.000Z"),
            customDomainVerificationStatus: null,
            salesCountForInventory: 0,
            successfulSalesCount: 0,
            ratings: { count: 0, average: 0, percentages: [0, 0, 0, 0, 0] },
            seller: { id: "seller-id", name: "Seller", avatar_url: "", profile_url: "", is_verified: false },
            savedWaitlistEnabled: false,
            currentSellerExternalId: "seller-external-id",
            existingFiles: [],
            setExistingFiles: vi.fn(),
            awsKey: "",
            s3Url: "",
            availableCountries: [],
            saving: false,
            saveBlocked,
            save: () => Promise.resolve(true),
            variantIdMappings: {},
            richContentIdMappings: {},
            fileIdMappings: {},
            richContentRemovedFileEmbedIds: {},
            deletedFileIds: new Set(),
            googleClientId: "",
            seller_refund_policy_enabled: false,
            seller_refund_policy: { title: "", fine_print: null },
            cancellationDiscountsEnabled: false,
            receiptEmailFrom: "seller@example.com",
            priceCheckerEnabled: false,
            webBuildPlayerEnabled: false,
            hasWebBuilds: false,
            customHtmlPagesEnabled: false,
            autoMarketingEnabled,
            waitlist,
            customHtmlStoreHostnames: [],
            customHtmlGlobalNavHosts: [],
            customHtmlGlobalNavPaths: [],
            contentUpdates: null,
            setContentUpdates: vi.fn(),
            webAppUploading,
            setWebAppUploading: vi.fn(),
            filesById: new Map(),
            aiGenerated: false,
            customAttributeNameSuggestions: [],
          }}
        >
          {children}
        </ProductEditContext.Provider>
      </CurrentSellerProvider>
    </DomainSettingsProvider>,
  );

describe("ProductEdit Layout save gating", () => {
  const unsavedFile = (uploadStatus: "uploading" | "failed"): FileEntry => ({
    id: "unsaved-file",
    display_name: "huge",
    description: null,
    extension: "ZIP",
    file_size: 1024,
    is_pdf: false,
    pdf_stamp_enabled: false,
    hide_kindle_and_read_buttons: false,
    is_streamable: false,
    stream_only: false,
    is_transcoding_in_progress: false,
    url: null,
    subtitle_files: [],
    thumbnail: null,
    status:
      uploadStatus === "uploading"
        ? {
            type: "unsaved",
            uploadStatus: { type: "uploading", progress: { percent: 0.1, bitrate: 0 } },
            url: "blob:huge",
          }
        : { type: "unsaved", uploadStatus: { type: "failed" }, url: "blob:huge" },
  });

  it("keeps the mobile section picker on the current section during an upload", () => {
    renderLayout(minor, { webAppUploading: true });

    fireEvent.change(screen.getByRole("combobox", { name: "Editor section" }), { target: { value: "content" } });

    expect(navigate).not.toHaveBeenCalled();
    expect(showAlert).toHaveBeenCalledWith("Your web app is still uploading, please wait...", "warning");
  });

  it("keeps the seller on the tab while a web app zip uploads", () => {
    renderLayout(minor, { webAppUploading: true });

    fireEvent.click(screen.getByRole("link", { name: "Content" }));

    expect(showAlert).toHaveBeenCalledWith("Your web app is still uploading, please wait...", "warning");
  });

  it("keeps Save disabled while a file is still uploading", () => {
    product.files = [unsavedFile("uploading")];
    renderLayout(minor);

    expect(screen.getByRole<HTMLButtonElement>("button", { name: "Save and continue" }).disabled).toBe(true);
  });

  it("keeps Save disabled while a generated thumbnail is still uploading", () => {
    product.files = [
      {
        ...unsavedFile("uploading"),
        status: { type: "unsaved", uploadStatus: { type: "uploaded" }, url: "blob:texture" },
        thumbnail: { url: "", signed_id: "", status: { type: "uploading" } },
      },
    ];
    renderLayout(minor);

    expect(screen.getByRole<HTMLButtonElement>("button", { name: "Save and continue" }).disabled).toBe(true);
  });

  it("does not let the thumbnail of a failed upload hold Save", () => {
    product.files = [
      { ...unsavedFile("failed"), thumbnail: { url: "", signed_id: "", status: { type: "uploading" } } },
    ];
    renderLayout(minor);

    expect(screen.getByRole<HTMLButtonElement>("button", { name: "Save and continue" }).disabled).toBe(false);
  });

  it("re-enables Save when the only unsaved file failed to upload", () => {
    product.files = [unsavedFile("failed")];
    renderLayout(minor);

    expect(screen.getByRole<HTMLButtonElement>("button", { name: "Save and continue" }).disabled).toBe(false);
  });
});

describe("ProductEdit Layout publish and unpublish", () => {
  it("keeps keyboard focus in the editor while unpublishing", async () => {
    let finishUnpublish!: () => void;
    setProductPublished.mockImplementationOnce(
      () => new Promise((resolve) => (finishUnpublish = () => resolve({ first_published_at: null }))),
    );
    product.files = [];
    product.is_published = true;
    renderLayout(minor);

    const trigger = screen.getByRole("button", { name: "More product actions" });
    fireEvent.click(trigger);
    fireEvent.click(screen.getByRole("button", { name: "Unpublish" }));

    await waitFor(() => expect(document.activeElement).toBe(trigger));
    expect(screen.getByRole("status").textContent).toBe("Unpublishing…");
    finishUnpublish();
    await waitFor(() =>
      expect(document.activeElement).toBe(screen.getByRole("region", { name: "Product editor controls" })),
    );
  });

  it("re-enables the buttons when unpublishing fails with an unexpected error", async () => {
    const reportErrorSpy = vi.fn();
    vi.stubGlobal("reportError", reportErrorSpy);
    setProductPublished.mockRejectedValueOnce(new TypeError("Unexpected token < in JSON"));
    product.files = [];
    product.is_published = true;
    renderLayout(minor);

    fireEvent.click(screen.getByRole("button", { name: "More product actions" }));
    fireEvent.click(screen.getByRole("button", { name: "Unpublish" }));

    await waitFor(() => expect(reportErrorSpy).toHaveBeenCalledTimes(1));
    expect(showAlert).toHaveBeenCalledWith("Something went wrong. Please try again.", "error");
    fireEvent.click(screen.getByRole("button", { name: "More product actions" }));
    expect(screen.getByRole<HTMLButtonElement>("button", { name: "Unpublish" }).disabled).toBe(false);
  });

  it("puts the date the publish recorded into the editor state", async () => {
    const updateProduct = vi.fn();
    matchHandle.current = "content";
    setProductPublished.mockResolvedValueOnce({ first_published_at: "2026-01-23T12:00:00Z" });
    product.files = [];
    product.is_published = false;
    renderLayout(minor, { updateProduct });

    fireEvent.click(screen.getByRole("button", { name: "Publish and continue" }));

    await waitFor(() =>
      expect(updateProduct).toHaveBeenCalledWith({
        is_published: true,
        first_published_at: "2026-01-23T12:00:00Z",
        publish_schedule: null,
        can_create_publish_schedule: false,
      }),
    );
  });
});

describe("ProductEdit Layout Discover gates", () => {
  it("takes the gates the publish response computed over the page-load snapshot", async () => {
    const setDiscoverEligibility = vi.fn();
    matchHandle.current = "content";
    // `alive` is a Discover gate and publishing flips it, so the snapshot the page loaded with
    // still says the listing is not alive. The Share tab read that as "This product is deleted".
    setProductPublished.mockResolvedValueOnce({
      first_published_at: "2026-01-23T12:00:00Z",
      is_listed_on_discover: false,
      discover_reasons: { alive: true, sale_made: false },
    });
    product.files = [];
    product.is_published = false;
    renderLayout(minor, { setDiscoverEligibility });

    fireEvent.click(screen.getByRole("button", { name: "Publish and continue" }));

    await waitFor(() =>
      expect(setDiscoverEligibility).toHaveBeenCalledWith({
        isListedOnDiscover: false,
        discoverReasons: { alive: true, sale_made: false },
      }),
    );
  });

  it("keeps the snapshot when the response carries no gates", async () => {
    const setDiscoverEligibility = vi.fn();
    matchHandle.current = "content";
    setProductPublished.mockResolvedValueOnce({ first_published_at: null });
    product.files = [];
    product.is_published = false;
    renderLayout(minor, { setDiscoverEligibility });

    fireEvent.click(screen.getByRole("button", { name: "Publish and continue" }));

    await waitFor(() => expect(showAlert).toHaveBeenCalledWith("Published!", "success"));
    expect(setDiscoverEligibility).not.toHaveBeenCalled();
  });
});

describe("ProductEdit Layout scheduled publishing", () => {
  const pending = { status: "scheduled", label: "December 2, 2026 at 9:30 AM PST", failure_message: null };

  it("drops a pending schedule from the editor state when the seller publishes by hand", async () => {
    const updateProduct = vi.fn();
    matchHandle.current = "content";
    setProductPublished.mockResolvedValueOnce({ first_published_at: "2026-01-23T12:00:00Z" });
    product.publish_schedule = pending;
    product.can_create_publish_schedule = true;
    renderLayout(minor, { updateProduct });

    expect(screen.getByText("Scheduled to publish on December 2, 2026 at 9:30 AM PST.")).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Publish and continue" }));

    await waitFor(() =>
      expect(updateProduct).toHaveBeenCalledWith(
        expect.objectContaining({ is_published: true, publish_schedule: null, can_create_publish_schedule: false }),
      ),
    );
  });
});

describe("ProductEdit Layout Share tab on a draft", () => {
  it("opens without the publish-first alert", () => {
    product.files = [];
    product.is_published = false;
    renderLayout(minor);

    vi.mocked(showAlert).mockClear();
    const click = fireEvent.click(screen.getByRole("link", { name: "Share" }));

    expect(click).toBe(true);
    expect(showAlert).not.toHaveBeenCalled();
  });

  it("stays on the Share tab when the seller publishes from it", async () => {
    const updateProduct = vi.fn();
    matchHandle.current = "share";
    setProductPublished.mockResolvedValueOnce({ first_published_at: "2026-01-23T12:00:00Z" });
    product.files = [];
    product.is_published = false;
    renderLayout(minor, { updateProduct });

    expect(screen.queryByRole("button", { name: "Publish and continue" })).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Publish" }));

    await waitFor(() =>
      expect(updateProduct).toHaveBeenCalledWith({
        is_published: true,
        first_published_at: "2026-01-23T12:00:00Z",
        publish_schedule: null,
        can_create_publish_schedule: false,
      }),
    );
    expect(navigate).not.toHaveBeenCalled();
  });

  it("sends the seller back to Content when they unpublish from Share", async () => {
    matchHandle.current = "share";
    setProductPublished.mockResolvedValueOnce({ first_published_at: null });
    product.files = [];
    product.is_published = true;
    renderLayout(minor);

    fireEvent.click(screen.getByRole("button", { name: "More product actions" }));
    fireEvent.click(screen.getByRole("button", { name: "Unpublish" }));

    await waitFor(() =>
      expect(navigate).toHaveBeenCalledWith("/products/product-permalink/edit/content", {
        state: "focus-editor-header",
      }),
    );
  });

  it("sends a coffee product back to its Product tab when they unpublish from Share", async () => {
    matchHandle.current = "share";
    setProductPublished.mockResolvedValueOnce({ first_published_at: null });
    product.files = [];
    product.is_published = true;
    product.native_type = "coffee";
    renderLayout(minor);

    fireEvent.click(screen.getByRole("button", { name: "More product actions" }));
    fireEvent.click(screen.getByRole("button", { name: "Unpublish" }));

    await waitFor(() =>
      expect(navigate).toHaveBeenCalledWith("/products/product-permalink/edit", { state: "focus-editor-header" }),
    );
  });
});

describe("ProductEdit Share tab controls", () => {
  const renderShareTab = (is_published: boolean) => {
    product.files = [];
    product.is_published = is_published;
    return renderLayout(minor, {
      autoMarketingEnabled: true,
      waitlist: { count: 3, blocked_reason: null, email: null },
      children: <ShareTab />,
    });
  };

  it("lets a draft set profile sections and the Discover category", () => {
    renderShareTab(false);

    expect(screen.getByTestId("profile-sections")).toBeTruthy();
    expect(screen.getByTestId("taxonomy-editor")).toBeTruthy();
  });

  it("keeps the share and checkout controls off a draft and says why", () => {
    renderShareTab(false);

    expect(screen.queryByTestId("share-buttons")).toBeNull();
    expect(
      screen.getByText("Share links appear here once you publish. Unpublished products don't appear on your profile."),
    ).toBeTruthy();
  });

  it("shows the share and checkout controls once published", () => {
    renderShareTab(true);

    expect(screen.getByTestId("share-buttons")).toBeTruthy();
    expect(
      screen.queryByText(
        "Share links appear here once you publish. Unpublished products don't appear on your profile.",
      ),
    ).toBeNull();
  });

  it("keeps the waitlist, launch and cart recovery cards off a draft", () => {
    renderShareTab(false);

    expect(screen.queryByTestId("waitlist-card")).toBeNull();
    expect(screen.queryByTestId("launch-card")).toBeNull();
    expect(screen.queryByTestId("cart-recovery-card")).toBeNull();
  });

  it("shows the waitlist, launch and cart recovery cards once published", () => {
    renderShareTab(true);

    expect(screen.getByTestId("waitlist-card")).toBeTruthy();
    expect(screen.getByTestId("launch-card")).toBeTruthy();
    expect(screen.getByTestId("cart-recovery-card")).toBeTruthy();
  });
});

describe("ProductEdit Layout when saving is blocked until a reload", () => {
  it("disables Save without claiming a save is in progress", () => {
    product.files = [];
    renderLayout(minor, { saveBlocked: true });

    const button = screen.getByRole<HTMLButtonElement>("button", { name: "Save and continue" });
    expect(button.disabled).toBe(true);
    expect(screen.queryByText("Saving changes...")).toBeNull();
  });
});

describe("ProductEdit Layout under-18 banner", () => {
  it("points a minor outside the guardian countries at payouts starting at 18", () => {
    renderLayout({ ...minor, legalGuardianUnsupported: true });

    expect(
      screen.getByText(/cannot verify a seller under 18 in your country, even with a legal guardian/u),
    ).toBeTruthy();
    expect(
      screen.getByText(
        /If our payment partner has paused card payments on your account, customers cannot pay by card until then/u,
      ),
    ).toBeTruthy();
    expect(screen.queryByText(/take orders/u)).toBeNull();
    expect(screen.getByRole("link", { name: "Review your payout setup" }).getAttribute("href")).toBe(
      "/settings/payments",
    );
    expect(screen.queryByRole("link", { name: "Add a guardian" })).toBeNull();
  });

  it("still asks a US minor with no guardian on file to add one", () => {
    renderLayout({ ...minor, legalGuardianUnsupported: false });

    expect(screen.getByText(/a parent or guardian needs to be added to your account/u)).toBeTruthy();
    expect(screen.getByRole("link", { name: "Add a guardian" }).getAttribute("href")).toBe("/settings/payments");
    expect(screen.queryByText(/cannot verify a seller under 18/u)).toBeNull();
  });
});
