// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";

import { searchProductOfferCodes } from "$app/data/offer_code";
import { cast } from "$app/utils/cast";

import { CurrentSellerProvider, type CurrentSeller } from "$app/components/CurrentSeller";
import { DomainSettingsProvider } from "$app/components/DomainSettings";
import { ProductTab } from "$app/components/ProductEdit/ProductTab";
import { ProductEditContext, type OfferCode, type Product } from "$app/components/ProductEdit/state";

type ProductEditContextValue = NonNullable<React.ContextType<typeof ProductEditContext>>;

const thumbnailUploads = vi.hoisted(() => ({ createThumbnail: vi.fn(), deleteThumbnail: vi.fn() }));
const THUMBNAIL = { guid: "thumb-1", url: "https://cdn.example.com/thumb.png" };

vi.mock("react-router-dom", () => ({
  Link: ({ to, children }: { to: string; children?: React.ReactNode }) => <a href={to}>{children}</a>,
  useMatches: () => [{ handle: "product" }],
  useNavigate: () => vi.fn(),
}));

vi.mock("$app/components/Preview", () => ({ Preview: () => null }));
vi.mock("$app/components/ProductEdit/Layout", () => ({
  Layout: ({ children }: { children?: React.ReactNode }) => <div>{children}</div>,
  useProductUrl: () => "https://seller.test.gumroad.com/l/product-permalink",
}));
vi.mock("$app/components/ProductEdit/ProductPreview", () => ({ ProductPreview: () => null }));
vi.mock("$app/components/ProductEdit/ProductTab/DescriptionEditor", () => ({
  DescriptionEditor: () => null,
  useImageUpload: () => ({ isUploading: false, setImagesUploading: vi.fn() }),
}));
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
vi.mock("$app/data/offer_code", () => ({ searchProductOfferCodes: vi.fn() }));
vi.mock("$app/data/publish_product", () => ({ setProductPublished: vi.fn() }));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));
vi.mock("$app/data/thumbnails", () => thumbnailUploads);
vi.mock("$app/utils/directUpload", () => ({
  uploadFileWithRetry: () => Promise.resolve({ signed_id: "signed-1" }),
  uploadErrorMessage: () => "Could not upload that file.",
}));
vi.mock("$app/utils/image", async (importOriginal) => ({
  ...(await importOriginal<typeof import("$app/utils/image")>()),
  getImageDimensionsFromFile: () => Promise.resolve({ height: 600, width: 600 }),
}));
vi.mock("$app/utils/prepareImageForUpload", () => ({
  isLikelyImageFile: () => true,
  prepareImageForUpload: (file: File) => Promise.resolve(file),
  heicDecodingLikely: () => false,
}));

beforeAll(() => {
  const url = (path: string) => () => path;
  Object.assign(globalThis, {
    Routes: {
      custom_domain_coffee_url: url("/coffee"),
      checkout_upsells_path: url("/checkout/upsells"),
      edit_link_path: url("/products/product-permalink/edit"),
      follow_user_from_embed_form_url: url("/follow_from_embed_form"),
      new_email_path: url("/emails/new"),
      settings_payments_path: url("/settings/payments"),
      short_link_url: url("/l/product-permalink"),
    },
  });
});

afterEach(() => {
  cleanup();
});

const seller: CurrentSeller = {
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

const baseProduct: Product = {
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

const renderProductTab = (
  product: Product,
  currentSeller: CurrentSeller = seller,
  updateProduct: (update: Partial<Product> | ((product: Product) => void)) => void = vi.fn(),
  contextOverrides: Partial<ProductEditContextValue> = {},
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
            saveBlocked: false,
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
            autoMarketingEnabled: false,
            waitlist: null,
            customHtmlStoreHostnames: [],
            customHtmlGlobalNavHosts: [],
            customHtmlGlobalNavPaths: [],
            contentUpdates: null,
            setContentUpdates: vi.fn(),
            webAppUploading: false,
            setWebAppUploading: vi.fn(),
            filesById: new Map(),
            aiGenerated: false,
            customAttributeNameSuggestions: [],
            ...contextOverrides,
          }}
        >
          <ProductTab />
        </ProductEditContext.Provider>
      </CurrentSellerProvider>
    </DomainSettingsProvider>,
  );

describe("ProductTab naming fields", () => {
  it("says where the name, call to action and summary appear", () => {
    renderProductTab(baseProduct);

    expect(
      screen.getByRole("textbox", { name: "Name", description: "Shown as the title at the top of your product page." }),
    ).toBeTruthy();
    expect(
      screen.getByRole("combobox", {
        name: "Call to action",
        description:
          "The text on the buy button of your product page. The button shows other text at times, such as “Choose an option”.",
      }),
    ).toBeTruthy();
    expect(
      screen.getByRole("textbox", {
        name: "Summary",
        description: "Shown below the call to action on your product page.",
      }),
    ).toBeTruthy();
  });
});

const defaultOfferCode: OfferCode = {
  id: "offer-code-id",
  code: "DEFAULT10",
  name: "DEFAULT10",
  discount: {
    type: "percent",
    percents: 10,
    product_ids: ["product-id"],
    expires_at: null,
    minimum_quantity: null,
    duration_in_billing_cycles: null,
    minimum_amount_cents: null,
  },
};

describe("ProductTab automatic discount code control", () => {
  it("renders it for a membership product, whose editor otherwise has no price section", () => {
    renderProductTab({ ...baseProduct, native_type: "membership", variants: [] });

    expect(screen.getByRole("switch", { name: "Automatically apply discount code" })).toBeTruthy();
  });

  it("starts the membership control on when the product already has a default code", () => {
    renderProductTab({
      ...baseProduct,
      native_type: "membership",
      variants: [],
      default_offer_code: defaultOfferCode,
    });

    expect(screen.getByRole("switch", { name: "Automatically apply discount code" })).toHaveProperty("checked", true);
  });

  it("still renders it for a non-membership product", () => {
    renderProductTab(baseProduct);

    expect(screen.getByRole("switch", { name: "Automatically apply discount code" })).toBeTruthy();
  });

  it("saves the selected code as the membership's default offer code", async () => {
    vi.mocked(searchProductOfferCodes).mockResolvedValue([defaultOfferCode]);
    const updateProduct = vi.fn();
    renderProductTab({ ...baseProduct, native_type: "membership", variants: [] }, seller, updateProduct);

    fireEvent.click(screen.getByRole("switch", { name: "Automatically apply discount code" }));
    fireEvent.focus(screen.getByPlaceholderText("Begin typing to select a discount code"));
    fireEvent.click(await screen.findByText("DEFAULT10"));

    await waitFor(() =>
      expect(updateProduct).toHaveBeenCalledWith({
        default_offer_code_id: "offer-code-id",
        default_offer_code: defaultOfferCode,
      }),
    );
  });
});

describe("ProductTab layout", () => {
  const picker = () => screen.queryByRole("radiogroup", { name: "Layout" });
  const product: Product = { ...baseProduct, product_layout: "classic" };

  it("puts the picked layout into the product that gets saved", () => {
    const updateProduct = vi.fn();
    renderProductTab(product, seller, updateProduct);

    expect(screen.getByRole("radio", { name: /^Classic/u }).getAttribute("aria-checked")).toBe("true");
    fireEvent.click(screen.getByRole("radio", { name: /^Side by side/u }));
    expect(updateProduct).toHaveBeenLastCalledWith({ product_layout: "side" });
  });

  it("says that Side by side needs a cover when the product has none", () => {
    renderProductTab({ ...product, product_layout: "side" });

    expect(screen.getByText(/Add a cover to see Side by side/u)).toBeTruthy();
  });

  it("offers no layout when the seller cannot choose one", () => {
    renderProductTab(baseProduct);

    expect(picker()).toBeNull();
  });

  it("offers no layout while a custom page replaces the product page", () => {
    renderProductTab({ ...product, custom_html: "<p>Mine</p>" }, seller, vi.fn(), { customHtmlPagesEnabled: true });

    expect(picker()).toBeNull();
  });
});

describe("ProductTab sold only with other products", () => {
  const toggle = () => screen.queryByRole("switch", { name: "Sell only with other products" });
  const product: Product = { ...baseProduct, add_on_only: true };
  const soldWith = (...names: string[]) => ({
    soldWith: { any: false, products: names.map((name) => ({ name, url: `/l/${name}` })) },
  });

  it("puts the switch into the product that gets saved", () => {
    const updateProduct = vi.fn();
    renderProductTab({ ...product, add_on_only: false }, seller, updateProduct, soldWith("Course"));

    expect(screen.queryByText(/Offered at checkout with/u)).toBeNull();
    fireEvent.click(screen.getByRole("switch", { name: "Sell only with other products" }));
    expect(updateProduct).toHaveBeenLastCalledWith({ add_on_only: true });
  });

  it.each([
    ["the products that offer it", soldWith("Course", "Pro"), "Offered at checkout with Course and Pro."],
    ["how many more offer it", soldWith("A", "B", "C", "D", "E"), "Offered at checkout with A, B, C, and 2 more."],
    [
      "that every other product offers it",
      { soldWith: { any: true, products: [] } },
      "Offered at checkout with any other product of yours.",
    ],
  ])("says %s", (_, context, message) => {
    renderProductTab(product, seller, vi.fn(), context);

    expect(screen.getByText(message, { exact: false })).toBeTruthy();
    expect(screen.getByRole("link", { name: "Manage upsells" }).getAttribute("href")).toBe("/checkout/upsells");
  });

  it("warns that nobody can buy it while no upsell offers it", () => {
    renderProductTab(product, seller, vi.fn(), soldWith());

    expect(screen.getByText(/Nobody can buy this product until an active upsell offers it/u)).toBeTruthy();
    expect(screen.getByRole("link", { name: "Manage upsells" }).getAttribute("href")).toBe("/checkout/upsells");
  });

  it.each([
    ["points to upsells before the switch is on and an upsell offers it", false, soldWith(), true],
    ["leaves upsells out when an upsell offers it", false, soldWith("Course"), false],
    ["leaves upsells out when the switch is on, because the notice links to them", true, soldWith(), false],
  ])("%s", (_, enabled, context, pointsToUpsells) => {
    renderProductTab({ ...product, add_on_only: enabled }, seller, vi.fn(), context);

    expect(screen.getByText(/Buyers can only add this product at checkout/u).textContent).toBe(
      `Buyers can only add this product at checkout, when they buy a product you offer it with.${
        pointsToUpsells ? " Use upsells to choose those products." : ""
      }`,
    );
  });

  it("offers no switch when the seller cannot limit how the product is sold", () => {
    renderProductTab(baseProduct);

    expect(toggle()).toBeNull();
  });
});

describe("ProductTab first published date", () => {
  it("shows the date the listing first went live", () => {
    renderProductTab({ ...baseProduct, first_published_at: "2026-01-23T12:00:00Z" });

    // The month name is locale-dependent, so assert on the label and the date's own parts.
    const line = screen.getByText(/^First published /u);
    expect(line.textContent).toContain("23");
    expect(line.textContent).toContain("2026");
  });

  it("shows nothing for a listing published before the date was recorded", () => {
    renderProductTab(baseProduct);

    expect(screen.queryByText(/^First published /u)).toBeNull();
  });
});

describe("ProductTab shipping exclusions", () => {
  const physicalProduct: Product = {
    ...baseProduct,
    native_type: "physical",
    shipping_destinations: [{ country_code: "ELSEWHERE", one_item_rate_cents: 0, multiple_items_rate_cents: 0 }],
  };
  const physicalContext = {
    isPhysical: true,
    availableCountries: [
      { code: "ELSEWHERE", name: "Elsewhere" },
      { code: "US", name: "United States" },
    ],
  };

  it("shows empty exclusion controls for an editor payload that predates the exclusion list", () => {
    // Leaving the key out of state is what lets an untouched save keep the server's list.
    const { shipping_excluded_country_codes: _omitted, ...payloadWithoutExclusions } = physicalProduct;
    const updateProduct = vi.fn<(update: Partial<Product> | ((product: Product) => void)) => void>();
    renderProductTab(cast<Product>(payloadWithoutExclusions), seller, updateProduct, physicalContext);

    expect(screen.getByText("Do not ship to")).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Remove excluded country" })).toBeNull();
    expect(updateProduct.mock.calls.some(([update]) => "shipping_excluded_country_codes" in update)).toBe(false);

    fireEvent.click(screen.getByRole("button", { name: "Add excluded country" }));

    expect(updateProduct).toHaveBeenCalledWith({ shipping_excluded_country_codes: [""] });
  });

  it("passes a loaded exclusion list through to the editor", () => {
    const updateProduct = vi.fn();
    renderProductTab(
      { ...physicalProduct, shipping_excluded_country_codes: ["US"] },
      seller,
      updateProduct,
      physicalContext,
    );

    fireEvent.click(screen.getByRole("button", { name: "Remove excluded country" }));

    expect(updateProduct).toHaveBeenCalledWith({ shipping_excluded_country_codes: [] });
  });
});

const selectThumbnailFile = (container: HTMLElement) => {
  const thumbnailSection = Array.from(container.querySelectorAll("section")).find(
    (section) => section.querySelector("h2")?.textContent === "Thumbnail",
  );
  const input = thumbnailSection?.querySelector('input[type="file"]');
  if (!(input instanceof HTMLInputElement)) throw new Error("Expected the Thumbnail section's file input");
  // The picker's `value` is reset after every change, so happy-dom needs a setter for that write.
  let pickerValue = "C:\\fakepath\\thumb.png";
  Object.defineProperty(input, "value", {
    configurable: true,
    get: () => pickerValue,
    set: (value: string) => {
      pickerValue = value;
    },
  });
  Object.defineProperty(input, "files", {
    configurable: true,
    value: [new File(["pixels"], "thumb.png", { type: "image/png" })],
  });
  fireEvent.change(input);
};

describe("ProductTab thumbnail", () => {
  it("hands an upload to the page, so a tab that mounts again still shows the thumbnail", async () => {
    const setThumbnail = vi.fn();
    const { container } = renderProductTab(baseProduct, seller, vi.fn(), { setThumbnail });
    thumbnailUploads.createThumbnail.mockResolvedValue(THUMBNAIL);

    selectThumbnailFile(container);

    await waitFor(() => expect(setThumbnail).toHaveBeenCalledWith(THUMBNAIL));
  });
});
