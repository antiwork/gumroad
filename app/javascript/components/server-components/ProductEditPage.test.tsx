// @vitest-environment happy-dom

import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import {
  HiddenVariantContentConflictError,
  markFileRemoved,
  reconcileFileRemovalsWithEmbeds,
  type SaveProductResponse,
  saveProductError,
  UnconfirmedSaveError,
} from "$app/data/product_edit";
import { buildDeletionOperations, confirmRemovedVariantPageDeletions } from "$app/data/product_save_contract";
import { cast } from "$app/utils/cast";

import { resolveCopiedFileEmbeds } from "$app/components/ProductEdit/ContentTab/resolveCopiedFileEmbeds";
import { CancellationDiscountSelector } from "$app/components/ProductEdit/ProductTab/CancellationDiscountSelector";
import { ShippingDestinationsEditor } from "$app/components/ProductEdit/ProductTab/ShippingDestinationsEditor";
import { type FileEntry, ProductEditContext, type Product, type Version } from "$app/components/ProductEdit/state";
import { type ImageUploadSettings, useImageUploadSettings } from "$app/components/RichTextEditor";
import { showAlert } from "$app/components/server-components/Alert";
import { ProductEditPage, type ProductEditPageProps } from "$app/components/server-components/ProductEditPage";

type ProductEditContextValue = NonNullable<React.ContextType<typeof ProductEditContext>>;

const contextCapture: {
  current: ProductEditContextValue | null;
  showCancellationDiscount: boolean;
  showShippingEditor: boolean;
  renders: number;
} = {
  current: null,
  showCancellationDiscount: false,
  showShippingEditor: false,
  renders: 0,
};
const saveProductMock = vi.hoisted(() => vi.fn());
const applyRichContentPageSaveResponseSpy = vi.hoisted(() => vi.fn());
const imageSettingsCapture: { current: ImageUploadSettings | null } = { current: null };
const imageUploads = vi.hoisted((): { pending: ((error: Error | null, blob: { key: string }) => void)[] } => ({
  pending: [],
}));
vi.mock("@rails/activestorage", () => ({
  DirectUpload: class {
    create(callback: (error: Error | null, blob: { key: string }) => void) {
      imageUploads.pending.push(callback);
    }
  },
}));

vi.mock("react-router-dom", async (importOriginal) => ({
  ...(await importOriginal<typeof import("react-router-dom")>()),
  createBrowserRouter: () => ({}),
  RouterProvider: () => {
    imageSettingsCapture.current = useImageUploadSettings();
    return (
      <ProductEditContext.Consumer>
        {(value) => {
          contextCapture.current = value;
          // Wired the way ProductTab wires it, so the editor's own controls drive the page state.
          if (contextCapture.showShippingEditor && value)
            return (
              <ShippingDestinationsEditor
                shippingDestinations={value.product.shipping_destinations}
                onChange={(shipping_destinations) => value.updateProduct({ shipping_destinations })}
                excludedCountryCodes={value.product.shipping_excluded_country_codes}
                onExcludedCountryCodesChange={(shipping_excluded_country_codes) =>
                  value.updateProduct({ shipping_excluded_country_codes })
                }
              />
            );
          if (contextCapture.showCancellationDiscount) {
            contextCapture.renders += 1;
            const MAX_EDITOR_RENDERS = 20;
            // Bound the broken effect loop so the regression fails without hanging the runner.
            if (contextCapture.renders > MAX_EDITOR_RENDERS) return <p role="alert">Editor did not settle</p>;
            return <CancellationDiscountSelector />;
          }
          return null;
        }}
      </ProductEditContext.Consumer>
    );
  },
}));

vi.mock("$app/data/product_edit", async (importOriginal) => {
  const original = await importOriginal<typeof import("$app/data/product_edit")>();
  return {
    ...original,
    saveProduct: saveProductMock,
    applyRichContentPageSaveResponse: (...args: Parameters<typeof original.applyRichContentPageSaveResponse>) => {
      applyRichContentPageSaveResponseSpy(...args);
      return original.applyRichContentPageSaveResponse(...args);
    },
  };
});

vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));

beforeEach(() => {
  contextCapture.current = null;
  contextCapture.showCancellationDiscount = false;
  contextCapture.showShippingEditor = false;
  contextCapture.renders = 0;
  saveProductMock.mockReset();
  imageUploads.pending.length = 0;
});

afterEach(cleanup);

it("saves changed state after the active save reconciles server ids", async () => {
  const product: Product = {
    name: "Initial name",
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
    variants: [
      {
        id: "local-version-id",
        newlyAdded: true,
        name: "Version",
        description: "",
        max_purchase_count: null,
        integrations: { discord: false, circle: false, google_calendar: false },
        rich_content: [],
        price_difference_cents: 0,
      },
    ],
    has_same_rich_content_for_all_variants: false,
    is_multiseat_license: false,
    call_limitation_info: null,
    require_shipping: false,
    cancellation_discount: null,
    default_offer_code: null,
    public_files: [],
    community_chat_enabled: false,
    confirmed_removed_variant_ids: [],
    confirmed_removed_rich_content_ids: [],
  };
  const props: ProductEditPageProps = {
    product,
    id: "product-id",
    unique_permalink: "product-permalink",
    thumbnail: null,
    refund_policies: [],
    currency_type: "usd",
    is_tiered_membership: false,
    can_close_membership_tiers: false,
    can_set_printed_editions: false,
    can_print_with_lulu: false,
    is_listed_on_discover: false,
    user_under_review: false,
    risk_review_reason: null,
    discover_reasons: {},
    is_physical: false,
    profile_sections: [],
    taxonomies: [],
    taxonomy_attributes: [],
    earliest_membership_price_change_date: "2026-08-10T00:00:00.000Z",
    custom_domain_verification_status: null,
    sales_count_for_inventory: 0,
    ratings: { count: 0, average: 0, percentages: [0, 0, 0, 0, 0] },
    seller: { id: "seller-id", name: "Seller", avatar_url: "", profile_url: "", is_verified: false },
    existing_files: [],
    current_seller_external_id: "seller-external-id",
    aws_key: "",
    s3_url: "",
    available_countries: [],
    google_client_id: "",
    seller_refund_policy_enabled: false,
    seller_refund_policy: { title: "", fine_print: null },
    cancellation_discounts_enabled: false,
    receipt_email_from: "seller@example.com",
    price_checker_enabled: false,
    web_build_player_enabled: false,
    has_web_builds: false,
    custom_html_pages_enabled: false,
    auto_marketing_enabled: false,
    waitlist: null,
    custom_html_store_hostnames: [],
    custom_html_global_nav_hosts: [],
    custom_html_global_nav_paths: [],
    successful_sales_count: 0,
    ai_generated: false,
    custom_attribute_name_suggestions: [],
  };
  const requests: { resolve: (response: SaveProductResponse) => void }[] = [];
  saveProductMock.mockImplementation(() => new Promise<SaveProductResponse>((resolve) => requests.push({ resolve })));

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  let firstSave: Promise<boolean> | undefined;
  act(() => {
    firstSave = contextCapture.current?.save();
  });
  await waitFor(() => expect(saveProductMock).toHaveBeenCalledOnce());

  act(() => contextCapture.current?.updateProduct({ name: "Changed name" }));
  await waitFor(() => expect(contextCapture.current?.product.name).toBe("Changed name"));

  let secondSave: Promise<boolean> | undefined;
  act(() => {
    secondSave = contextCapture.current?.save();
  });
  expect(saveProductMock).toHaveBeenCalledOnce();

  await act(async () => {
    requests[0]?.resolve({ variant_id_mappings: { "local-version-id": "server-version-id" } });
    await firstSave;
  });
  await waitFor(() => expect(saveProductMock).toHaveBeenCalledTimes(2));

  const secondProduct: unknown = saveProductMock.mock.calls[1]?.[1];
  expect(secondProduct).toMatchObject({ name: "Changed name", variants: [{ id: "server-version-id" }] });
  expect(secondProduct).not.toHaveProperty("variants.0.newlyAdded");

  await act(async () => {
    requests[1]?.resolve({});
    await secondSave;
  });
  await expect(secondSave).resolves.toBe(true);
});

// Pins gumroad-private#2023: `applyCanonicalIds` used to look up a page's SENT
// snapshot (source_id, move_source_scope/id) with a Map keyed on the page id
// alone. Page ids are unique per scope, not globally — a product-level page
// and a variant page (or two variants') can carry the same id mid-move, and
// the second scope's entry silently clobbered the first in that Map. The next
// reconciliation pass then applied one variant's move/source bookkeeping to
// the OTHER variant's page, corrupting the record the server-side "same
// content page more than once" guard checks against. Scope-qualifying the
// lookup key (this fix) keeps each variant's reconciliation reading its own
// sent snapshot even when two pages happen to share a raw id.
it("reconciles same-id pages in different variant scopes using each variant's own sent snapshot", async () => {
  const product: Product = {
    name: "Tiered product",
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
    variants: [
      {
        id: "tier-a",
        name: "Tier A",
        description: "",
        max_purchase_count: null,
        integrations: { discord: false, circle: false, google_calendar: false },
        // Same client id as tier-b's page below — plausible after a shared/
        // per-tier toggle round-trip generates both from the same source pass.
        rich_content: [
          {
            id: "shared-client-id",
            title: "A",
            description: {},
            updated_at: "2026-01-01T00:00:00Z",
            move_source_scope: null,
            move_source_id: "server-source-a",
            source_id: "server-source-a",
          },
        ],
        price_difference_cents: 0,
      },
      {
        id: "tier-b",
        name: "Tier B",
        description: "",
        max_purchase_count: null,
        integrations: { discord: false, circle: false, google_calendar: false },
        rich_content: [
          {
            id: "shared-client-id",
            title: "B",
            description: {},
            updated_at: "2026-01-01T00:00:00Z",
            move_source_scope: null,
            move_source_id: "server-source-b",
            source_id: "server-source-b",
          },
        ],
        price_difference_cents: 0,
      },
    ],
    has_same_rich_content_for_all_variants: false,
    is_multiseat_license: false,
    call_limitation_info: null,
    require_shipping: false,
    cancellation_discount: null,
    default_offer_code: null,
    public_files: [],
    community_chat_enabled: false,
    confirmed_removed_variant_ids: [],
    confirmed_removed_rich_content_ids: [],
  };
  const props: ProductEditPageProps = {
    product,
    id: "product-id",
    unique_permalink: "product-permalink",
    thumbnail: null,
    refund_policies: [],
    currency_type: "usd",
    is_tiered_membership: true,
    can_close_membership_tiers: false,
    can_set_printed_editions: false,
    can_print_with_lulu: false,
    is_listed_on_discover: false,
    user_under_review: false,
    risk_review_reason: null,
    discover_reasons: {},
    is_physical: false,
    profile_sections: [],
    taxonomies: [],
    taxonomy_attributes: [],
    earliest_membership_price_change_date: "2026-08-10T00:00:00.000Z",
    custom_domain_verification_status: null,
    sales_count_for_inventory: 0,
    ratings: { count: 0, average: 0, percentages: [0, 0, 0, 0, 0] },
    seller: { id: "seller-id", name: "Seller", avatar_url: "", profile_url: "", is_verified: false },
    existing_files: [],
    current_seller_external_id: "seller-external-id",
    aws_key: "",
    s3_url: "",
    available_countries: [],
    google_client_id: "",
    seller_refund_policy_enabled: false,
    seller_refund_policy: { title: "", fine_print: null },
    cancellation_discounts_enabled: false,
    receipt_email_from: "seller@example.com",
    price_checker_enabled: false,
    web_build_player_enabled: false,
    has_web_builds: false,
    custom_html_pages_enabled: false,
    auto_marketing_enabled: false,
    waitlist: null,
    custom_html_store_hostnames: [],
    custom_html_global_nav_hosts: [],
    custom_html_global_nav_paths: [],
    successful_sales_count: 0,
    ai_generated: false,
    custom_attribute_name_suggestions: [],
  };

  saveProductMock.mockResolvedValue({
    rich_content_id_mappings: { "shared-client-id": "server-page-canonical" },
    rich_content_id_mappings_by_scope: {
      "tier-a": { "shared-client-id": "server-page-a" },
      "tier-b": { "shared-client-id": "server-page-b" },
    },
  } satisfies SaveProductResponse);

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  await act(async () => {
    await contextCapture.current?.save();
  });

  const savedProduct = contextCapture.current?.product;
  const tierA = savedProduct?.variants.find((v) => v.name === "Tier A");
  const tierB = savedProduct?.variants.find((v) => v.name === "Tier B");
  // What must NOT happen is tier B's bookkeeping being overwritten with tier
  // A's sent snapshot (or vice versa): with the bug, a
  // scope-blind Map key made tier B's reconciliation read tier A's ScopedPage
  // (scope "tier-a"), so `sentScope` ("tier-a") mismatched tier B's real
  // `currentScope` ("tier-b") and `movedAfterRequest` went true — falsely
  // reintroducing move_source_scope="tier-a" on a page the server actually
  // committed cleanly in tier B's own scope. Fixed, each variant reads its own
  // snapshot, matches its own scope, and the move bookkeeping is cleared.
  expect(tierA?.rich_content[0]?.id).toBe("server-page-a");
  expect(tierB?.rich_content[0]?.id).toBe("server-page-b");
  expect(contextCapture.current?.richContentIdMappings["tier-a\u0000shared-client-id"]).toBe("server-page-a");
  expect(contextCapture.current?.richContentIdMappings["tier-b\u0000shared-client-id"]).toBe("server-page-b");
  expect(tierA?.rich_content[0]?.title).toBe("A");
  expect(tierB?.rich_content[0]?.title).toBe("B");
  expect(tierB?.rich_content[0]).not.toHaveProperty("move_source_scope");
  expect(tierB?.rich_content[0]).not.toHaveProperty("source_id");
  expect(tierA?.rich_content[0]).not.toHaveProperty("move_source_scope");
  expect(tierA?.rich_content[0]).not.toHaveProperty("source_id");
});

// Pins gumroad-private#2023 follow-up (Greptile P1): applyCanonicalIds keyed
// sentPagesById by the SENT variant id, but read it back with variant.id
// AFTER the variant-id remap loop had already rewritten it to the canonical
// server id — so a page moved into a variant created by this very save
// missed its sent snapshot and lost move_source_scope/move_source_id/
// source_id, leaving the next save unable to represent the move.
it("keeps a newly-created variant's move provenance after its own id is remapped", async () => {
  const product: Product = {
    name: "Tiered product",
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
    variants: [
      {
        id: "local-new-tier",
        newlyAdded: true,
        name: "New Tier",
        description: "",
        max_purchase_count: null,
        integrations: { discord: false, circle: false, google_calendar: false },
        rich_content: [
          {
            id: "moved-page",
            title: "Moved",
            description: {},
            updated_at: "2026-01-01T00:00:00Z",
            move_source_scope: null,
            move_source_id: "server-shared-source",
            source_id: "server-shared-source",
          },
        ],
        price_difference_cents: 0,
      },
    ],
    has_same_rich_content_for_all_variants: false,
    is_multiseat_license: false,
    call_limitation_info: null,
    require_shipping: false,
    cancellation_discount: null,
    default_offer_code: null,
    public_files: [],
    community_chat_enabled: false,
    confirmed_removed_variant_ids: [],
    confirmed_removed_rich_content_ids: [],
  };
  const props: ProductEditPageProps = {
    product,
    id: "product-id",
    unique_permalink: "product-permalink",
    thumbnail: null,
    refund_policies: [],
    currency_type: "usd",
    is_tiered_membership: true,
    can_close_membership_tiers: false,
    can_set_printed_editions: false,
    can_print_with_lulu: false,
    is_listed_on_discover: false,
    user_under_review: false,
    risk_review_reason: null,
    discover_reasons: {},
    is_physical: false,
    profile_sections: [],
    taxonomies: [],
    taxonomy_attributes: [],
    earliest_membership_price_change_date: "2026-08-10T00:00:00.000Z",
    custom_domain_verification_status: null,
    sales_count_for_inventory: 0,
    ratings: { count: 0, average: 0, percentages: [0, 0, 0, 0, 0] },
    seller: { id: "seller-id", name: "Seller", avatar_url: "", profile_url: "", is_verified: false },
    existing_files: [],
    current_seller_external_id: "seller-external-id",
    aws_key: "",
    s3_url: "",
    available_countries: [],
    google_client_id: "",
    seller_refund_policy_enabled: false,
    seller_refund_policy: { title: "", fine_print: null },
    cancellation_discounts_enabled: false,
    receipt_email_from: "seller@example.com",
    price_checker_enabled: false,
    web_build_player_enabled: false,
    has_web_builds: false,
    custom_html_pages_enabled: false,
    auto_marketing_enabled: false,
    waitlist: null,
    custom_html_store_hostnames: [],
    custom_html_global_nav_hosts: [],
    custom_html_global_nav_paths: [],
    successful_sales_count: 0,
    ai_generated: false,
    custom_attribute_name_suggestions: [],
  };

  saveProductMock.mockResolvedValue({
    variant_id_mappings: { "local-new-tier": "server-new-tier" },
    rich_content_id_mappings: { "moved-page": "server-page-canonical" },
    rich_content_id_mappings_by_scope: {
      "local-new-tier": { "moved-page": "server-page-canonical" },
    },
  } satisfies SaveProductResponse);
  applyRichContentPageSaveResponseSpy.mockClear();

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  await act(async () => {
    await contextCapture.current?.save();
  });

  // applyRichContentPageSaveResponse's 5th arg (sentScope) comes from the
  // sentPagesById lookup. With the bug, the lookup missed (keyed by the
  // pre-remap local variant id, read back by the post-remap canonical id),
  // so `sent` was undefined and sentScope fell through to undefined instead
  // of the canonical variant id it was actually sent under — collapsing
  // `hasScopeContext` to false and skipping the branch that correctly
  // updates move provenance for a page moved into a variant this save
  // itself created.
  const call = applyRichContentPageSaveResponseSpy.mock.calls[0];
  expect(call).toBeDefined();
  const sentScope: unknown = call?.[3];
  expect(sentScope).toBe("server-new-tier");
  expect(contextCapture.current?.richContentIdMappings["server-new-tier\u0000moved-page"]).toBe(
    "server-page-canonical",
  );
});

const buildTier = (id: string, name: string, richContent: Product["rich_content"]): Version => ({
  id,
  name,
  description: "",
  max_purchase_count: null,
  integrations: { discord: false, circle: false, google_calendar: false },
  rich_content: richContent,
  price_difference_cents: 0,
});

const buildTieredProduct = (variants: Version[]): Product => ({
  name: "Tiered product",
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
  variants,
  has_same_rich_content_for_all_variants: false,
  is_multiseat_license: false,
  call_limitation_info: null,
  require_shipping: false,
  cancellation_discount: null,
  default_offer_code: null,
  public_files: [],
  community_chat_enabled: false,
  confirmed_removed_variant_ids: [],
  confirmed_removed_rich_content_ids: [],
});

const buildTieredProps = (product: Product): ProductEditPageProps => ({
  product,
  id: "product-id",
  unique_permalink: "product-permalink",
  thumbnail: null,
  refund_policies: [],
  currency_type: "usd",
  is_tiered_membership: true,
  can_close_membership_tiers: false,
  can_set_printed_editions: false,
  can_print_with_lulu: false,
  is_listed_on_discover: false,
  user_under_review: false,
  risk_review_reason: null,
  discover_reasons: {},
  is_physical: false,
  profile_sections: [],
  taxonomies: [],
  taxonomy_attributes: [],
  earliest_membership_price_change_date: "2026-08-10T00:00:00.000Z",
  custom_domain_verification_status: null,
  sales_count_for_inventory: 0,
  ratings: { count: 0, average: 0, percentages: [0, 0, 0, 0, 0] },
  seller: { id: "seller-id", name: "Seller", avatar_url: "", profile_url: "", is_verified: false },
  existing_files: [],
  current_seller_external_id: "seller-external-id",
  aws_key: "",
  s3_url: "",
  available_countries: [],
  google_client_id: "",
  seller_refund_policy_enabled: false,
  seller_refund_policy: { title: "", fine_print: null },
  cancellation_discounts_enabled: false,
  receipt_email_from: "seller@example.com",
  price_checker_enabled: false,
  web_build_player_enabled: false,
  has_web_builds: false,
  custom_html_pages_enabled: false,
  auto_marketing_enabled: false,
  waitlist: null,
  custom_html_store_hostnames: [],
  custom_html_global_nav_hosts: [],
  custom_html_global_nav_paths: [],
  successful_sales_count: 0,
  ai_generated: false,
  custom_attribute_name_suggestions: [],
});

describe("shipping exclusion rows without a country", () => {
  const physicalProps = (shipping_excluded_country_codes: string[]): ProductEditPageProps => ({
    ...buildTieredProps({
      ...buildTieredProduct([]),
      native_type: "physical",
      variants: [],
      require_shipping: true,
      shipping_destinations: [{ country_code: "ELSEWHERE", one_item_rate_cents: 0, multiple_items_rate_cents: 0 }],
      shipping_excluded_country_codes,
    }),
    is_tiered_membership: false,
    is_physical: true,
  });
  const save = async () => {
    let saved: boolean | undefined;
    await act(async () => {
      saved = await contextCapture.current?.save();
    });
    return saved;
  };

  it("refuses to save until the seller chooses a country", async () => {
    saveProductMock.mockResolvedValue({});
    render(<ProductEditPage {...physicalProps(["US", ""])} />);

    expect(await save()).toBe(false);
    expect(saveProductMock).not.toHaveBeenCalled();
    expect(showAlert).toHaveBeenCalledWith("Choose a country to exclude, or remove the empty row.", "error");

    act(() => contextCapture.current?.updateProduct({ shipping_excluded_country_codes: ["US", "DE"] }));

    expect(await save()).toBe(true);
    expect(saveProductMock.mock.lastCall?.[1]).toMatchObject({ shipping_excluded_country_codes: ["US", "DE"] });
  });

  it("saves once the last destination is removed, which also hides the unchosen row", async () => {
    contextCapture.showShippingEditor = true;
    saveProductMock.mockResolvedValue({});
    render(
      <ProductEditPage
        {...physicalProps(["US"])}
        available_countries={[
          { code: "ELSEWHERE", name: "Elsewhere" },
          { code: "US", name: "United States" },
          { code: "DE", name: "Germany" },
        ]}
      />,
    );

    fireEvent.click(screen.getByRole("button", { name: "Add excluded country" }));
    expect(await save()).toBe(false);

    fireEvent.click(screen.getByRole("button", { name: "Remove shipping destination" }));
    expect(screen.queryByText("Do not ship to")).toBeNull();

    expect(await save()).toBe(true);
    expect(saveProductMock.mock.lastCall?.[1]).toMatchObject({
      shipping_destinations: [],
      shipping_excluded_country_codes: ["US", ""],
    });
  });

  it("saves once the empty row is removed", async () => {
    saveProductMock.mockResolvedValue({});
    render(<ProductEditPage {...physicalProps([""])} />);

    expect(await save()).toBe(false);

    act(() => contextCapture.current?.updateProduct({ shipping_excluded_country_codes: [] }));

    expect(await save()).toBe(true);
    expect(saveProductMock.mock.lastCall?.[1]).toMatchObject({ shipping_excluded_country_codes: [] });
  });
});

describe("cancellation discount editing", () => {
  it.each([
    null,
    { discount: { type: "percent", percents: 10 }, duration_in_billing_cycles: 3 },
  ] satisfies Product["cancellation_discount"][])("settles without rewriting the loaded discount %j", (discount) => {
    contextCapture.showCancellationDiscount = true;
    const product: Product = {
      ...buildTieredProduct([]),
      native_type: "membership",
      variants: [],
      cancellation_discount: discount,
    };
    render(<ProductEditPage {...buildTieredProps(product)} cancellation_discounts_enabled />);

    expect(screen.queryByText("Editor did not settle")).toBeNull();
    expect(contextCapture.current?.product.cancellation_discount).toEqual(discount);

    act(() => contextCapture.current?.updateProduct({ name: "Updated membership" }));
    expect(screen.queryByText("Editor did not settle")).toBeNull();
    expect(contextCapture.current?.product.name).toBe("Updated membership");
    expect(contextCapture.current?.product.cancellation_discount).toEqual(discount);
  });

  it("saves creation, percentage changes, duration changes, and removal without repeated updates", async () => {
    contextCapture.showCancellationDiscount = true;
    const product: Product = { ...buildTieredProduct([]), native_type: "membership", variants: [] };
    saveProductMock.mockResolvedValue({});
    render(<ProductEditPage {...buildTieredProps(product)} cancellation_discounts_enabled />);
    expect(screen.queryByText("Editor did not settle")).toBeNull();

    fireEvent.click(screen.getByLabelText("Offer a cancellation discount"));
    fireEvent.change(screen.getByRole("textbox", { name: "Fixed amount" }), { target: { value: "1.25" } });
    expect(contextCapture.current?.product.cancellation_discount).toEqual({
      discount: { type: "fixed", cents: 125 },
      duration_in_billing_cycles: null,
    });

    fireEvent.click(screen.getByRole("radio", { name: "Percentage" }));
    fireEvent.change(screen.getByRole("textbox", { name: "Percentage" }), { target: { value: "15" } });
    fireEvent.change(screen.getByLabelText("Duration in billing cycles"), { target: { value: "2" } });
    await act(async () => {
      await contextCapture.current?.save();
    });
    expect(saveProductMock.mock.lastCall?.[1]).toMatchObject({
      cancellation_discount: { discount: { type: "percent", percents: 15 }, duration_in_billing_cycles: 2 },
    });
    expect(screen.queryByText("Editor did not settle")).toBeNull();

    fireEvent.click(screen.getByLabelText("Offer a cancellation discount"));
    await act(async () => {
      await contextCapture.current?.save();
    });
    expect(saveProductMock.mock.lastCall?.[1]).toMatchObject({ cancellation_discount: null });
    expect(screen.queryByText("Editor did not settle")).toBeNull();
  });
});

// Pins the in-flight cross-scope move path: the scoped sentPagesById lookup
// keys on the page's CURRENT container, so a page the seller moves to another
// tier while the save request runs would miss its sent snapshot. The
// `sentPage ?? page` fallback then compared the page's move fields against
// themselves, wrongly entering the "source committed and deleted" branch and
// erasing the move provenance — the next save never deleted the row this save
// created in the old tier. The raw-id fallback (for ids sent under exactly
// one scope) restores the sent snapshot, so `movedAfterRequest` records the
// created row as the source the next save must remove.
it("keeps move provenance for a page moved to another tier while the save was in flight", async () => {
  const product = buildTieredProduct([
    buildTier("tier-a", "Tier A", [
      {
        id: "in-flight-page",
        newlyAdded: true,
        title: "Moved mid-save",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
    buildTier("tier-b", "Tier B", []),
  ]);
  const props = buildTieredProps(product);

  const requests: { resolve: (response: SaveProductResponse) => void }[] = [];
  saveProductMock.mockImplementation(() => new Promise<SaveProductResponse>((resolve) => requests.push({ resolve })));

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  let save: Promise<boolean> | undefined;
  act(() => {
    save = contextCapture.current?.save();
  });
  await waitFor(() => expect(saveProductMock).toHaveBeenCalledOnce());

  // The seller moves the page from tier A to tier B while the request runs —
  // the same mutation prepareRichContentPagesForMove produces for a newly
  // added page (move_source_scope only; no source row exists yet).
  act(() =>
    contextCapture.current?.updateProduct((current) => {
      const tierA = current.variants.find((variant) => variant.id === "tier-a");
      const tierB = current.variants.find((variant) => variant.id === "tier-b");
      const page = tierA?.rich_content[0];
      if (!tierA || !tierB || !page) throw new Error("expected both tiers and the in-flight page");
      tierA.rich_content = [];
      tierB.rich_content = [{ ...page, move_source_scope: "tier-a" }];
    }),
  );

  await act(async () => {
    requests[0]?.resolve({
      rich_content_id_mappings: { "in-flight-page": "server-page-a" },
      rich_content_id_mappings_by_scope: { "tier-a": { "in-flight-page": "server-page-a" } },
    } satisfies SaveProductResponse);
    await save;
  });

  // The save committed the page in tier A; the row it created is now the
  // exact source the next save must remove when it commits the move to tier
  // B. Erasing this bookkeeping orphans the tier A row.
  const tierB = contextCapture.current?.product.variants.find((variant) => variant.id === "tier-b");
  expect(tierB?.rich_content[0]).toMatchObject({
    id: "server-page-a",
    move_source_scope: "tier-a",
    move_source_id: "server-page-a",
    source_id: "server-page-a",
  });
});

// Same in-flight move, but the raw id was sent under TWO scopes (the
// duplicated-id state this PR legitimizes). The raw-id fallback must not give
// up just because the id appeared twice: the tier B copy that stayed put
// claims its own sent entry via the scoped lookup, so tier A's entry is the
// only unclaimed one and still identifies the moved page's snapshot — keeping
// its provenance and its own scope's canonical id (the global map holds the
// other scope's row).
it("keeps move provenance for an in-flight move when the raw id was sent in two scopes", async () => {
  const product = buildTieredProduct([
    buildTier("tier-a", "Tier A", [
      {
        id: "dup-page",
        newlyAdded: true,
        title: "A",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
    buildTier("tier-b", "Tier B", [
      {
        id: "dup-page",
        newlyAdded: true,
        title: "B",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
    buildTier("tier-c", "Tier C", []),
  ]);
  const props = buildTieredProps(product);

  const requests: { resolve: (response: SaveProductResponse) => void }[] = [];
  saveProductMock.mockImplementation(() => new Promise<SaveProductResponse>((resolve) => requests.push({ resolve })));

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  let save: Promise<boolean> | undefined;
  act(() => {
    save = contextCapture.current?.save();
  });
  await waitFor(() => expect(saveProductMock).toHaveBeenCalledOnce());

  act(() =>
    contextCapture.current?.updateProduct((current) => {
      const tierA = current.variants.find((variant) => variant.id === "tier-a");
      const tierC = current.variants.find((variant) => variant.id === "tier-c");
      const page = tierA?.rich_content[0];
      if (!tierA || !tierC || !page) throw new Error("expected the tiers and the in-flight page");
      tierA.rich_content = [];
      tierC.rich_content = [{ ...page, move_source_scope: "tier-a" }];
    }),
  );

  await act(async () => {
    requests[0]?.resolve({
      rich_content_id_mappings: { "dup-page": "server-row-b" },
      rich_content_id_mappings_by_scope: {
        "tier-a": { "dup-page": "server-row-a" },
        "tier-b": { "dup-page": "server-row-b" },
      },
    } satisfies SaveProductResponse);
    await save;
  });

  const tierB = contextCapture.current?.product.variants.find((variant) => variant.id === "tier-b");
  const tierC = contextCapture.current?.product.variants.find((variant) => variant.id === "tier-c");
  // Tier B's page stayed put: it takes its own scope's canonical id and
  // carries no move bookkeeping.
  expect(tierB?.rich_content[0]?.id).toBe("server-row-b");
  expect(tierB?.rich_content[0]).not.toHaveProperty("move_source_scope");
  // The moved page adopts tier A's canonical row (the global map points at
  // tier B's row) and records that row as the source to remove next save.
  expect(tierC?.rich_content[0]).toMatchObject({
    id: "server-row-a",
    move_source_scope: "tier-a",
    move_source_id: "server-row-a",
    source_id: "server-row-a",
  });
});

// Hardest ambiguity: BOTH same-id pages move to new tiers during the save, so
// neither claims its sent entry and the unclaimed set alone cannot tell them
// apart. Each page's move_source_scope marker — written when its move began,
// which is the scope it was sent under — identifies its own snapshot. Losing
// them here would erase both pages' provenance and orphan both source rows.
it("keeps both pages' move provenance when two same-id pages move during the save", async () => {
  const product = buildTieredProduct([
    buildTier("tier-a", "Tier A", [
      {
        id: "dup-page",
        newlyAdded: true,
        title: "A",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
    buildTier("tier-b", "Tier B", [
      {
        id: "dup-page",
        newlyAdded: true,
        title: "B",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
    buildTier("tier-c", "Tier C", []),
    buildTier("tier-d", "Tier D", []),
  ]);
  const props = buildTieredProps(product);

  const requests: { resolve: (response: SaveProductResponse) => void }[] = [];
  saveProductMock.mockImplementation(() => new Promise<SaveProductResponse>((resolve) => requests.push({ resolve })));

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  let save: Promise<boolean> | undefined;
  act(() => {
    save = contextCapture.current?.save();
  });
  await waitFor(() => expect(saveProductMock).toHaveBeenCalledOnce());

  act(() =>
    contextCapture.current?.updateProduct((current) => {
      const [tierA, tierB, tierC, tierD] = current.variants;
      const pageA = tierA?.rich_content[0];
      const pageB = tierB?.rich_content[0];
      if (!tierA || !tierB || !tierC || !tierD || !pageA || !pageB)
        throw new Error("expected the tiers and both in-flight pages");
      tierA.rich_content = [];
      tierB.rich_content = [];
      tierC.rich_content = [{ ...pageA, move_source_scope: "tier-a" }];
      tierD.rich_content = [{ ...pageB, move_source_scope: "tier-b" }];
    }),
  );

  await act(async () => {
    requests[0]?.resolve({
      rich_content_id_mappings: { "dup-page": "server-row-b" },
      rich_content_id_mappings_by_scope: {
        "tier-a": { "dup-page": "server-row-a" },
        "tier-b": { "dup-page": "server-row-b" },
      },
    } satisfies SaveProductResponse);
    await save;
  });

  const tierC = contextCapture.current?.product.variants.find((variant) => variant.id === "tier-c");
  const tierD = contextCapture.current?.product.variants.find((variant) => variant.id === "tier-d");
  expect(tierC?.rich_content[0]).toMatchObject({
    id: "server-row-a",
    move_source_scope: "tier-a",
    move_source_id: "server-row-a",
    source_id: "server-row-a",
  });
  expect(tierD?.rich_content[0]).toMatchObject({
    id: "server-row-b",
    move_source_scope: "tier-b",
    move_source_id: "server-row-b",
    source_id: "server-row-b",
  });
});

// Chained move: tier A's page lands in tier B while tier B's same-id page
// moves on to tier C, all during one in-flight save. Tier A's page now sits
// on tier B's sent key, so a lookup that trusts the current scoped key binds
// it to tier B's snapshot and leaves tier B's page to consume tier A's —
// swapping both pages' canonical ids and provenance, so the next save can
// delete the wrong source rows. The matcher must treat a marked page's
// scoped key as someone else's entry and resolve both pages through their
// move_source_scope markers instead.
it("resolves a chained in-flight move without swapping the two pages' snapshots", async () => {
  const product = buildTieredProduct([
    buildTier("tier-a", "Tier A", [
      {
        id: "dup-page",
        newlyAdded: true,
        title: "A",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
    buildTier("tier-b", "Tier B", [
      {
        id: "dup-page",
        newlyAdded: true,
        title: "B",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
    buildTier("tier-c", "Tier C", []),
  ]);
  const props = buildTieredProps(product);

  const requests: { resolve: (response: SaveProductResponse) => void }[] = [];
  saveProductMock.mockImplementation(() => new Promise<SaveProductResponse>((resolve) => requests.push({ resolve })));

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  let save: Promise<boolean> | undefined;
  act(() => {
    save = contextCapture.current?.save();
  });
  await waitFor(() => expect(saveProductMock).toHaveBeenCalledOnce());

  act(() =>
    contextCapture.current?.updateProduct((current) => {
      const [tierA, tierB, tierC] = current.variants;
      const pageA = tierA?.rich_content[0];
      const pageB = tierB?.rich_content[0];
      if (!tierA || !tierB || !tierC || !pageA || !pageB)
        throw new Error("expected the tiers and both in-flight pages");
      tierA.rich_content = [];
      tierB.rich_content = [{ ...pageA, move_source_scope: "tier-a" }];
      tierC.rich_content = [{ ...pageB, move_source_scope: "tier-b" }];
    }),
  );

  await act(async () => {
    requests[0]?.resolve({
      rich_content_id_mappings: { "dup-page": "server-row-b" },
      rich_content_id_mappings_by_scope: {
        "tier-a": { "dup-page": "server-row-a" },
        "tier-b": { "dup-page": "server-row-b" },
      },
    } satisfies SaveProductResponse);
    await save;
  });

  const tierB = contextCapture.current?.product.variants.find((variant) => variant.id === "tier-b");
  const tierC = contextCapture.current?.product.variants.find((variant) => variant.id === "tier-c");
  // Tier A's page (now in tier B) keeps tier A's row and provenance.
  expect(tierB?.rich_content[0]).toMatchObject({
    id: "server-row-a",
    move_source_scope: "tier-a",
    move_source_id: "server-row-a",
    source_id: "server-row-a",
  });
  // Tier B's page (now in tier C) keeps tier B's row and provenance.
  expect(tierC?.rich_content[0]).toMatchObject({
    id: "server-row-b",
    move_source_scope: "tier-b",
    move_source_id: "server-row-b",
    source_id: "server-row-b",
  });
});

// A cancelled move erases move_source_scope, so marker absence does not prove
// a page never moved. Page P was SENT mid-move in tier B (marker tier-a);
// same-id page Q was sent unmarked in tier A. During the request, P moves
// back to tier A (cancelling its marker) while Q moves on to tier C (marker
// tier-a). Every scope/id/marker signal now fits two opposite assignments —
// only the reconciliation_id stamped at send time can tell P and Q apart.
// Binding by current scope would hand P tier A's row and Q tier B's row,
// swapping their provenance and deleting the wrong rows on the next save.
it("matches pages by their send-time stamp when a cancelled move erases the marker", async () => {
  const product = buildTieredProduct([
    buildTier("tier-a", "Tier A", [
      {
        id: "dup-page",
        newlyAdded: true,
        title: "Q",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
    buildTier("tier-b", "Tier B", [
      {
        id: "dup-page",
        newlyAdded: true,
        title: "P",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
        move_source_scope: "tier-a",
      },
    ]),
    buildTier("tier-c", "Tier C", []),
  ]);
  const props = buildTieredProps(product);

  const requests: { resolve: (response: SaveProductResponse) => void }[] = [];
  saveProductMock.mockImplementation(() => new Promise<SaveProductResponse>((resolve) => requests.push({ resolve })));

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  let save: Promise<boolean> | undefined;
  act(() => {
    save = contextCapture.current?.save();
  });
  await waitFor(() => expect(saveProductMock).toHaveBeenCalledOnce());

  act(() =>
    contextCapture.current?.updateProduct((current) => {
      const [tierA, tierB, tierC] = current.variants;
      const pageQ = tierA?.rich_content[0];
      const pageP = tierB?.rich_content[0];
      if (!tierA || !tierB || !tierC || !pageQ || !pageP)
        throw new Error("expected the tiers and both in-flight pages");
      // P moves back to its source: prepareRichContentPagesForMove cancels
      // the marker. Q moves on to tier C and records its own move.
      const cancelledP = { ...pageP };
      delete cancelledP.move_source_scope;
      tierA.rich_content = [cancelledP];
      tierB.rich_content = [];
      tierC.rich_content = [{ ...pageQ, move_source_scope: "tier-a" }];
    }),
  );

  await act(async () => {
    requests[0]?.resolve({
      rich_content_id_mappings: { "dup-page": "server-row-p" },
      rich_content_id_mappings_by_scope: {
        "tier-a": { "dup-page": "server-row-q" },
        "tier-b": { "dup-page": "server-row-p" },
      },
    } satisfies SaveProductResponse);
    await save;
  });

  const tierA = contextCapture.current?.product.variants.find((variant) => variant.id === "tier-a");
  const tierC = contextCapture.current?.product.variants.find((variant) => variant.id === "tier-c");
  // P (now back in tier A) owns tier B's committed row and must delete it
  // when the next save lands the page in tier A.
  expect(tierA?.rich_content[0]).toMatchObject({
    title: "P",
    id: "server-row-p",
    move_source_scope: "tier-b",
    move_source_id: "server-row-p",
    source_id: "server-row-p",
  });
  // Q (now in tier C) owns tier A's committed row.
  expect(tierC?.rich_content[0]).toMatchObject({
    title: "Q",
    id: "server-row-q",
    move_source_scope: "tier-a",
    move_source_id: "server-row-q",
    source_id: "server-row-q",
  });
});

// The save-time reconciliation_id stamp lands on pages that the last-saved
// baseline clone predates. That difference is save plumbing — a save that
// touches no page content must not report updated content, or a seller with
// sales gets the customer-notification prompt for pages they never edited.
it("does not report a content update when only the send-time stamp differs", async () => {
  const product = buildTieredProduct([
    buildTier("tier-a", "Tier A", [
      {
        id: "existing-page",
        title: "Unchanged",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
  ]);
  const props = { ...buildTieredProps(product), successful_sales_count: 5 };

  saveProductMock.mockResolvedValue({} satisfies SaveProductResponse);
  vi.mocked(showAlert).mockClear();

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  await act(async () => {
    await contextCapture.current?.save();
  });

  expect(showAlert).toHaveBeenCalledWith("Changes saved!", "success");
});

// A failed upload's embed is stripped from the save, so it must not read as
// changed content either — otherwise a seller with sales gets the
// customer-notification prompt for content that was never published.
describe("a failed upload's embed", () => {
  const failedFile: FileEntry = {
    id: "failed-file",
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
    status: { type: "unsaved", uploadStatus: { type: "failed" }, url: "blob:huge" },
    thumbnail: null,
  };
  const body = { type: "paragraph", content: [{ type: "text", text: "Body" }] };
  const embed = { type: "fileEmbed", attrs: { id: failedFile.id, uid: "uid-1" } };

  const renderWithSales = async () => {
    const product = buildTieredProduct([
      buildTier("tier-a", "Tier A", [
        {
          id: "existing-page",
          title: "Unchanged",
          description: { type: "doc", content: [body] },
          updated_at: "2026-01-01T00:00:00Z",
        },
      ]),
    ]);
    saveProductMock.mockResolvedValue({} satisfies SaveProductResponse);
    vi.mocked(showAlert).mockClear();
    render(<ProductEditPage {...buildTieredProps(product)} successful_sales_count={5} />);
    await waitFor(() => expect(contextCapture.current).not.toBeNull());
  };
  const setTierA = (files: FileEntry[], content: object[]) =>
    act(() =>
      contextCapture.current?.updateProduct((current) => {
        current.files = files;
        current.variants
          .find((variant) => variant.id === "tier-a")
          ?.rich_content.forEach((page) => {
            page.description = { type: "doc", content };
          });
      }),
    );
  const save = async () => {
    vi.mocked(showAlert).mockClear();
    await act(async () => {
      await contextCapture.current?.save();
    });
  };

  it("does not report a content update, and says the file was not saved", async () => {
    await renderWithSales();
    setTierA([failedFile], [body, embed]);

    await save();

    expect(contextCapture.current?.contentUpdates).toBeNull();
    expect(showAlert).toHaveBeenCalledWith("Changes saved, except 1 file that did not upload.", "warning");
  });

  it("keeps the failed-file note when the save also returns a warning", async () => {
    await renderWithSales();
    setTierA([failedFile], [body, embed]);
    saveProductMock.mockResolvedValue({ warning_message: "The following offer code is invalid: SAVE10." });

    await save();

    expect(showAlert).toHaveBeenCalledWith(
      "Changes saved, except 1 file that did not upload. The following offer code is invalid: SAVE10.",
      "warning",
    );
  });

  it("does not warn about a failed file whose embed the seller deleted", async () => {
    await renderWithSales();
    // Backspace on the embed removes the node but leaves the failed entry in files.
    setTierA([failedFile], [body]);

    await save();

    expect(showAlert).toHaveBeenCalledWith("Changes saved!", "success");
  });

  it("does not report a content update when the failed row is removed after a save", async () => {
    await renderWithSales();
    setTierA([failedFile], [body, embed]);
    await save();

    setTierA([], [body]);
    await save();

    expect(contextCapture.current?.contentUpdates).toBeNull();
    expect(showAlert).toHaveBeenCalledWith("Changes saved!", "success");
  });

  it("offers to notify buyers about saved edits before asking to reload another tab's changes", async () => {
    await renderWithSales();
    setTierA([], [body, { type: "paragraph", content: [{ type: "text", text: "New lesson" }] }]);
    saveProductMock.mockResolvedValueOnce({ kept_newer_content: true } satisfies SaveProductResponse);

    await save();
    expect(contextCapture.current?.saveBlocked).toBe(true);
    expect(contextCapture.current?.contentUpdates).toEqual({ uniquePermalinkOrVariantIds: ["tier-a"] });
    expect(screen.queryByRole("dialog")).toBeNull();
    act(() => contextCapture.current?.setContentUpdates(null));
    expect(await screen.findByRole("dialog", { name: "Reload the page to keep editing" })).toBeTruthy();
  });

  it("reports a content update when Upload again succeeds after a save", async () => {
    await renderWithSales();
    setTierA([failedFile], [body, embed]);
    await save();

    // "Upload again" keeps the file id, so only the status tells the two saves apart.
    setTierA(
      [{ ...failedFile, status: { type: "unsaved", uploadStatus: { type: "uploaded" }, url: "blob:huge" } }],
      [body, embed],
    );
    await save();

    expect(contextCapture.current?.contentUpdates).toEqual({ uniquePermalinkOrVariantIds: ["tier-a"] });
  });
});

// A finished upload whose block never reached the submitted page is dropped from the product with
// no server error and no row on reload, so the save must say so instead of "Changes saved!"
// (gp#2502).
describe("a finished upload that no submitted page embeds", () => {
  const uploadedFile: FileEntry = {
    id: "uploaded-file",
    display_name: "terms",
    description: null,
    extension: "TXT",
    file_size: 1024,
    is_pdf: false,
    pdf_stamp_enabled: false,
    hide_kindle_and_read_buttons: false,
    is_streamable: false,
    stream_only: false,
    is_transcoding_in_progress: false,
    url: "blob:terms",
    subtitle_files: [],
    status: { type: "unsaved", uploadStatus: { type: "uploaded" }, url: "blob:terms" },
    thumbnail: null,
  };
  const body = { type: "paragraph", content: [{ type: "text", text: "Body" }] };
  const uploadingFile: FileEntry = {
    ...uploadedFile,
    status: {
      type: "unsaved",
      uploadStatus: { type: "uploading", progress: { percent: 40, bitrate: 0 } },
      url: "blob:terms",
    },
  };

  const renderEditor = async () => {
    const product = buildTieredProduct([
      buildTier("tier-a", "Tier A", [
        {
          id: "existing-page",
          title: "Unchanged",
          description: { type: "doc", content: [body] },
          updated_at: "2026-01-01T00:00:00Z",
        },
      ]),
    ]);
    saveProductMock.mockResolvedValue({} satisfies SaveProductResponse);
    vi.mocked(showAlert).mockClear();
    render(<ProductEditPage {...buildTieredProps(product)} successful_sales_count={5} />);
    await waitFor(() => expect(contextCapture.current).not.toBeNull());
  };
  const setTierA = (files: FileEntry[], content: object[]) =>
    act(() =>
      contextCapture.current?.updateProduct((current) => {
        current.files = files;
        current.variants
          .find((variant) => variant.id === "tier-a")
          ?.rich_content.forEach((page) => {
            page.description = { type: "doc", content };
          });
      }),
    );
  const save = async () => {
    vi.mocked(showAlert).mockClear();
    await act(async () => {
      await contextCapture.current?.save();
    });
  };

  it("says the file is not on a page instead of reporting a plain save", async () => {
    await renderEditor();
    setTierA([uploadedFile], [body]);

    await save();

    expect(showAlert).toHaveBeenCalledWith(
      "Changes saved, except 1 file that isn't on a page. Add it to a page, then save again.",
      "warning",
    );
  });

  it("counts several such files and keeps a server warning after the note", async () => {
    await renderEditor();
    setTierA([uploadedFile, { ...uploadedFile, id: "uploaded-file-2" }], [body]);
    saveProductMock.mockResolvedValue({ warning_message: "The following offer code is invalid: SAVE10." });

    await save();

    expect(showAlert).toHaveBeenCalledWith(
      "Changes saved, except 2 files that aren't on a page. Add them to a page, then save again. The following offer code is invalid: SAVE10.",
      "warning",
    );
  });

  it("says nothing when the block is in the submitted page", async () => {
    await renderEditor();
    setTierA([uploadedFile], [body, { type: "fileEmbed", attrs: { id: uploadedFile.id, uid: "uid-1" } }]);

    await save();

    expect(showAlert).not.toHaveBeenCalledWith(expect.stringContaining("isn't on a page"), "warning");
  });

  it("keeps quiet about an upload still in flight, which holds Save anyway", async () => {
    await renderEditor();
    setTierA([uploadingFile], [body]);

    await save();

    expect(showAlert).toHaveBeenCalledWith("Changes saved!", "success");
  });
});

// Save must be released after an error the editor does not know, and stay off only when a retry
// could repeat changes the server already kept.
describe("a save that fails with an unexpected error", () => {
  const reportErrorSpy = vi.fn();
  beforeEach(() => {
    reportErrorSpy.mockReset();
    vi.stubGlobal("reportError", reportErrorSpy);
  });
  afterEach(() => vi.unstubAllGlobals());
  const renderEditor = async () => {
    const product = buildTieredProduct([
      buildTier("tier-a", "Tier A", [
        {
          id: "existing-page",
          title: "Unchanged",
          description: { type: "doc", content: [] },
          updated_at: "2026-01-01T00:00:00Z",
        },
      ]),
    ]);
    vi.mocked(showAlert).mockClear();
    render(<ProductEditPage {...buildTieredProps(product)} />);
    await waitFor(() => expect(contextCapture.current).not.toBeNull());
  };
  const save = async () => {
    let saved: boolean | undefined;
    await act(async () => {
      saved = await contextCapture.current?.save();
    });
    return saved;
  };

  it("releases the saving state and tells the seller, so Save can be pressed again", async () => {
    await renderEditor();
    saveProductMock.mockRejectedValueOnce(new TypeError("Unexpected response shape"));

    expect(await save()).toBe(false);

    expect(contextCapture.current?.saving).toBe(false);
    expect(reportErrorSpy).toHaveBeenCalledTimes(1);
    expect(showAlert).toHaveBeenCalledWith("Something went wrong while saving. Please try again.", "error");

    saveProductMock.mockResolvedValueOnce({} satisfies SaveProductResponse);
    expect(await save()).toBe(true);
    expect(saveProductMock).toHaveBeenCalledTimes(2);
  });

  it("keeps Save disabled and reports no success when a saved response cannot be reconciled", async () => {
    await renderEditor();
    saveProductMock.mockResolvedValueOnce({
      get variant_id_mappings(): Record<string, string> {
        throw new Error("reconcile failed");
      },
    } satisfies SaveProductResponse);

    expect(await save()).toBe(false);

    // The server kept the save but the editor holds stale ids, so another save must wait for a reload.
    expect(contextCapture.current?.saving).toBe(false);
    expect(contextCapture.current?.saveBlocked).toBe(true);
    expect(
      await screen.findByText("Your changes were saved, but this page could not refresh to match them."),
    ).toBeTruthy();
  });

  it("keeps Save disabled and reports the cause when the server's answer cannot be confirmed", async () => {
    await renderEditor();
    const cause = new SyntaxError("Unexpected end of JSON input");
    saveProductMock.mockRejectedValueOnce(new UnconfirmedSaveError(cause));

    expect(await save()).toBe(false);

    expect(contextCapture.current?.saving).toBe(false);
    expect(contextCapture.current?.saveBlocked).toBe(true);
    expect(reportErrorSpy).toHaveBeenCalledWith(cause);
    expect(
      await screen.findByText(
        "We could not confirm that your changes saved. Reload the page to check before saving again.",
      ),
    ).toBeTruthy();
  });

  it("requires a reload before saving over newer content from another tab", async () => {
    await renderEditor();
    saveProductMock.mockResolvedValueOnce({ kept_newer_content: true } satisfies SaveProductResponse);

    expect(await save()).toBe(false);
    expect(await screen.findByText("We saved your changes and kept newer content from another tab.")).toBeTruthy();
    expect(contextCapture.current?.saveBlocked).toBe(true);
    fireEvent.click(screen.getByRole("button", { name: "Keep this page open" }));
    expect(await save()).toBe(false);
    expect(saveProductMock).toHaveBeenCalledTimes(1);
  });

  it("refuses a later save from any caller while a reload is required", async () => {
    await renderEditor();
    saveProductMock.mockRejectedValueOnce(new UnconfirmedSaveError(new SyntaxError("Unexpected end of JSON input")));
    await save();
    saveProductMock.mockClear();

    expect(await save()).toBe(false);
    expect(saveProductMock).not.toHaveBeenCalled();
  });

  it("keeps the reload explanation on the page after the seller dismisses the modal", async () => {
    await renderEditor();
    saveProductMock.mockRejectedValueOnce(new UnconfirmedSaveError(new SyntaxError("Unexpected end of JSON input")));
    await save();

    fireEvent.click(await screen.findByRole("button", { name: "Keep this page open" }));

    expect(screen.queryByRole("dialog")).toBeNull();
    expect(screen.getByText(/Save is turned off until you reload\./u)).toBeTruthy();
    expect(screen.getByRole("button", { name: "Reload page" })).toBeTruthy();
  });

  it("keeps Save disabled while the page reloads after keeping version content", async () => {
    const reload = vi.fn();
    vi.stubGlobal("location", { ...window.location, reload });
    await renderEditor();
    saveProductMock.mockRejectedValueOnce(
      new HiddenVariantContentConflictError("conflict", [
        { id: "hidden-page", title: "Hidden", variant_name: "Tier A" },
      ]),
    );
    await save();
    saveProductMock.mockResolvedValueOnce({} satisfies SaveProductResponse);

    await act(async () => {
      fireEvent.click(await screen.findByRole("button", { name: /^Keep (?!shared).* content$/u }));
    });

    expect(reload).toHaveBeenCalledTimes(1);
    expect(contextCapture.current?.saving).toBe(false);
    expect(contextCapture.current?.saveBlocked).toBe(true);
  });
});

// Pins the missing-content reload guard (gp#2023 follow-up): every UI
// deletion path records the removed id into confirmed_removed_*_ids, so a
// page that is missing from browser state WITHOUT a confirmed id was lost by
// the session (blank editor mount, cross-visit state leak) — the seller never
// deleted it. The old save-time summary presented that loss as a deletion to
// confirm; the save must instead stop and offer a reload.
it("blocks the save and offers a reload when saved content is missing without a recorded deletion", async () => {
  const product = buildTieredProduct([
    buildTier("tier-a", "Tier A", [
      {
        id: "vanished-page",
        title: "Lesson 1",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
  ]);
  const props = buildTieredProps(product);

  saveProductMock.mockResolvedValue({} satisfies SaveProductResponse);

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  // The page vanishes from browser state with NO confirmed removal recorded —
  // the signature of a lost session record, never of a seller action.
  act(() =>
    contextCapture.current?.updateProduct((current) => {
      const tierA = current.variants.find((variant) => variant.id === "tier-a");
      if (!tierA) throw new Error("expected tier A");
      tierA.rich_content = [];
    }),
  );

  let saved: boolean | undefined;
  await act(async () => {
    saved = await contextCapture.current?.save();
  });

  expect(saved).toBe(false);
  expect(saveProductMock).not.toHaveBeenCalled();
  expect(screen.getByText("Some content couldn't be loaded")).toBeTruthy();
  expect(screen.getByText("Lesson 1")).toBeTruthy();
  expect(screen.getByText("Reload page")).toBeTruthy();
});

// The reload guard must not swallow real deletions: a page whose id IS in
// confirmed_removed_rich_content_ids was removed by the seller, so the
// existing save-time summary still runs and confirming it still saves.
it("keeps the deletion summary for content the seller explicitly removed", async () => {
  const product = buildTieredProduct([
    buildTier("tier-a", "Tier A", [
      {
        id: "removed-page",
        title: "Old lesson",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
  ]);
  const props = buildTieredProps(product);

  saveProductMock.mockResolvedValue({} satisfies SaveProductResponse);

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  // The seller deletes the page: the UI path removes it from state AND
  // records the confirmed id, exactly like the per-row delete modal does.
  act(() =>
    contextCapture.current?.updateProduct((current) => {
      const tierA = current.variants.find((variant) => variant.id === "tier-a");
      if (!tierA) throw new Error("expected tier A");
      tierA.rich_content = [];
      current.confirmed_removed_rich_content_ids = ["removed-page"];
    }),
  );

  let save: Promise<boolean> | undefined;
  act(() => {
    save = contextCapture.current?.save();
  });

  await waitFor(() => expect(screen.getByText("Save and delete content?")).toBeTruthy());
  expect(screen.queryByText("Some content couldn't be loaded")).toBeNull();
  expect(saveProductMock).not.toHaveBeenCalled();

  await act(async () => {
    fireEvent.click(screen.getByText("Yes, save and delete"));
    await save;
  });
  expect(saveProductMock).toHaveBeenCalledOnce();
  await expect(save).resolves.toBe(true);
});

// Deleting a whole tier must not trip the reload guard: the variant editors'
// removal path (confirmRemovedVariantPageDeletions) records the ids of the
// pages the tier held at that moment, so the guard sees seller intent for
// every page that went down with the tier.
it("keeps the deletion summary when a confirmed variant removal takes its pages with it", async () => {
  const product = buildTieredProduct([
    buildTier("tier-a", "Tier A", [
      {
        id: "tier-a-page",
        title: "Tier A lesson",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
    buildTier("tier-b", "Tier B", []),
  ]);
  const props = buildTieredProps(product);

  saveProductMock.mockResolvedValue({} satisfies SaveProductResponse);

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  // The seller removes the whole tier — the same mutation the variant
  // editors' confirmRemoval performs.
  act(() =>
    contextCapture.current?.updateProduct((current) => {
      const index = current.variants.findIndex((variant) => variant.id === "tier-a");
      const tierA = current.variants[index];
      if (index === -1 || !tierA) throw new Error("expected tier A");
      current.confirmed_removed_variant_ids = ["tier-a"];
      confirmRemovedVariantPageDeletions(
        current,
        tierA.rich_content,
        new Set(
          current.variants
            .filter((variant) => variant.id !== "tier-a")
            .flatMap((variant) => variant.rich_content.map(({ id }) => id)),
        ),
      );
      current.variants.splice(index, 1);
    }),
  );

  let save: Promise<boolean> | undefined;
  act(() => {
    save = contextCapture.current?.save();
  });

  await waitFor(() => expect(screen.getByText("Save and delete content?")).toBeTruthy());
  expect(screen.queryByText("Some content couldn't be loaded")).toBeNull();

  await act(async () => {
    fireEvent.click(screen.getByText("Yes, save and delete"));
    await save;
  });
  expect(saveProductMock).toHaveBeenCalledOnce();
  await expect(save).resolves.toBe(true);
});

// A page that moved OUT of a tier before the tier was deleted must not
// inherit the tier's confirmation: the tier no longer held it, so if the
// session later loses the page from its destination, that is lost content —
// the reload guard must block the save, or confirming would delete the
// page's stored row with no destination copy saved anywhere.
it("blocks the save when a page that left a deleted tier goes missing", async () => {
  const product = buildTieredProduct([
    buildTier("tier-a", "Tier A", [
      {
        id: "moved-page",
        title: "Moved lesson",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
    buildTier("tier-b", "Tier B", []),
  ]);
  const props = buildTieredProps(product);

  saveProductMock.mockResolvedValue({} satisfies SaveProductResponse);

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  act(() =>
    contextCapture.current?.updateProduct((current) => {
      const index = current.variants.findIndex((variant) => variant.id === "tier-a");
      const tierA = current.variants[index];
      const tierB = current.variants.find((variant) => variant.id === "tier-b");
      const page = tierA?.rich_content[0];
      if (index === -1 || !tierA || !tierB || !page) throw new Error("expected the tiers and the page");
      // The page moves to tier B first, so tier A holds nothing when the
      // seller deletes it — its confirmation covers no pages.
      tierA.rich_content = [];
      tierB.rich_content = [{ ...page, move_source_scope: "tier-a", move_source_id: page.id, source_id: page.id }];
      current.confirmed_removed_variant_ids = ["tier-a"];
      confirmRemovedVariantPageDeletions(
        current,
        tierA.rich_content,
        new Set(
          current.variants
            .filter((variant) => variant.id !== "tier-a")
            .flatMap((variant) => variant.rich_content.map(({ id }) => id)),
        ),
      );
      current.variants.splice(index, 1);
      // The session then loses the page from tier B — the gp#2023 bug class.
      tierB.rich_content = [];
    }),
  );

  let saved: boolean | undefined;
  await act(async () => {
    saved = await contextCapture.current?.save();
  });

  expect(saved).toBe(false);
  expect(saveProductMock).not.toHaveBeenCalled();
  expect(screen.getByText("Some content couldn't be loaded")).toBeTruthy();
  expect(screen.getByText("Moved lesson")).toBeTruthy();
});

// A tier deleted while a save is in flight can hold a page that same save is
// creating. The removal records the page's CLIENT id; the response then maps
// it to the canonical row id (reconcileConfirmedRemovalIds), so the next
// save's diff still reads the page as a confirmed deletion. Without the
// remapped record, the reload guard would block the seller's confirmed tier
// deletion after the response lands.
it("keeps the deletion summary when a tier deleted mid-save held a page that save created", async () => {
  const product = buildTieredProduct([
    buildTier("tier-a", "Tier A", [
      {
        id: "new-page",
        newlyAdded: true,
        title: "Brand new lesson",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
    buildTier("tier-b", "Tier B", []),
  ]);
  const props = buildTieredProps(product);

  const requests: { resolve: (response: SaveProductResponse) => void }[] = [];
  saveProductMock.mockImplementation(() => new Promise<SaveProductResponse>((resolve) => requests.push({ resolve })));

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  let firstSave: Promise<boolean> | undefined;
  act(() => {
    firstSave = contextCapture.current?.save();
  });
  await waitFor(() => expect(saveProductMock).toHaveBeenCalledOnce());

  // The seller deletes the tier while the save that creates its page runs.
  act(() =>
    contextCapture.current?.updateProduct((current) => {
      const index = current.variants.findIndex((variant) => variant.id === "tier-a");
      const tierA = current.variants[index];
      if (index === -1 || !tierA) throw new Error("expected tier A");
      current.confirmed_removed_variant_ids = ["tier-a"];
      confirmRemovedVariantPageDeletions(
        current,
        tierA.rich_content,
        new Set(
          current.variants
            .filter((variant) => variant.id !== "tier-a")
            .flatMap((variant) => variant.rich_content.map(({ id }) => id)),
        ),
      );
      current.variants.splice(index, 1);
    }),
  );

  await act(async () => {
    requests[0]?.resolve({
      rich_content_id_mappings: { "new-page": "server-new-page" },
      rich_content_id_mappings_by_scope: { "tier-a": { "new-page": "server-new-page" } },
    } satisfies SaveProductResponse);
    await firstSave;
  });

  saveProductMock.mockResolvedValue({} satisfies SaveProductResponse);
  let secondSave: Promise<boolean> | undefined;
  act(() => {
    secondSave = contextCapture.current?.save();
  });

  await waitFor(() => expect(screen.getByText("Save and delete content?")).toBeTruthy());
  expect(screen.queryByText("Some content couldn't be loaded")).toBeNull();

  await act(async () => {
    fireEvent.click(screen.getByText("Yes, save and delete"));
    await secondSave;
  });
  await expect(secondSave).resolves.toBe(true);
  // The second save carries the canonical row id as the confirmed deletion.
  const secondPayload: unknown = saveProductMock.mock.calls[1]?.[1];
  expect(secondPayload).toMatchObject({ confirmed_removed_rich_content_ids: ["server-new-page"] });
});

// The flat rich_content_id_mappings is last-write-wins across scopes, so when
// the same raw client id was sent in two tiers and one tier is deleted
// mid-save, remapping the recorded deletion through the flat map can point it
// at the OTHER tier's row — deletion intent against a row the seller kept.
// The remap must resolve through the deleted tier's scoped mapping instead.
it("remaps a mid-save tier deletion's page through its own scope, never the duplicate's", async () => {
  const product = buildTieredProduct([
    buildTier("tier-a", "Tier A", [
      {
        id: "dup-page",
        newlyAdded: true,
        title: "A lesson",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
    buildTier("tier-b", "Tier B", [
      {
        id: "dup-page",
        newlyAdded: true,
        title: "B lesson",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
  ]);
  const props = buildTieredProps(product);

  const requests: { resolve: (response: SaveProductResponse) => void }[] = [];
  saveProductMock.mockImplementation(() => new Promise<SaveProductResponse>((resolve) => requests.push({ resolve })));

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  let firstSave: Promise<boolean> | undefined;
  act(() => {
    firstSave = contextCapture.current?.save();
  });
  await waitFor(() => expect(saveProductMock).toHaveBeenCalledOnce());

  act(() =>
    contextCapture.current?.updateProduct((current) => {
      const index = current.variants.findIndex((variant) => variant.id === "tier-a");
      const tierA = current.variants[index];
      if (index === -1 || !tierA) throw new Error("expected tier A");
      current.confirmed_removed_variant_ids = ["tier-a"];
      confirmRemovedVariantPageDeletions(
        current,
        tierA.rich_content,
        new Set(
          current.variants
            .filter((variant) => variant.id !== "tier-a")
            .flatMap((variant) => variant.rich_content.map(({ id }) => id)),
        ),
      );
      current.variants.splice(index, 1);
    }),
  );

  await act(async () => {
    requests[0]?.resolve({
      // The flat map's last write points at tier B's row.
      rich_content_id_mappings: { "dup-page": "server-row-b" },
      rich_content_id_mappings_by_scope: {
        "tier-a": { "dup-page": "server-row-a" },
        "tier-b": { "dup-page": "server-row-b" },
      },
    } satisfies SaveProductResponse);
    await firstSave;
  });

  saveProductMock.mockResolvedValue({} satisfies SaveProductResponse);
  let secondSave: Promise<boolean> | undefined;
  act(() => {
    secondSave = contextCapture.current?.save();
  });

  // The deleted tier's page resolves through tier A's scope, so the guard
  // sees it as confirmed and the summary (not the reload guard) runs.
  await waitFor(() => expect(screen.getByText("Save and delete content?")).toBeTruthy());
  expect(screen.queryByText("Some content couldn't be loaded")).toBeNull();

  await act(async () => {
    fireEvent.click(screen.getByText("Yes, save and delete"));
    await secondSave;
  });
  await expect(secondSave).resolves.toBe(true);
  // Tier A's row is the confirmed deletion; tier B's row must never be.
  const secondPayload: unknown = saveProductMock.mock.calls[1]?.[1];
  expect(secondPayload).toMatchObject({ confirmed_removed_rich_content_ids: ["server-row-a"] });
});

// Presence must be judged per page, not per raw id: a same-id page in
// ANOTHER scope proves nothing about this one. Here tier A's saved page is
// lost while an unrelated page carrying the same raw id sits in tier B — an
// id-only check reads that as a move and lets the save through, and the
// legacy omission path could then delete the lost page's stored row. The
// send-time stamp identifies the page, so the guard must block.
it("blocks the save when a lost page's raw id survives only on a different page in another tier", async () => {
  const product = buildTieredProduct([
    buildTier("tier-a", "Tier A", [
      {
        id: "server-page",
        title: "Real lesson",
        description: {},
        updated_at: "2026-01-01T00:00:00Z",
      },
    ]),
    buildTier("tier-b", "Tier B", []),
  ]);
  const props = buildTieredProps(product);

  saveProductMock.mockResolvedValue({} satisfies SaveProductResponse);

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  // First save stamps the pages and moves the baseline to the stamped state.
  await act(async () => {
    await contextCapture.current?.save();
  });

  // The session loses tier A's page while an unrelated page reusing the same
  // raw id appears in tier B (a state leak, not a move: it lacks the lost
  // page's send-time stamp).
  act(() =>
    contextCapture.current?.updateProduct((current) => {
      const tierA = current.variants.find((variant) => variant.id === "tier-a");
      const tierB = current.variants.find((variant) => variant.id === "tier-b");
      if (!tierA || !tierB) throw new Error("expected both tiers");
      tierA.rich_content = [];
      tierB.rich_content = [
        { id: "server-page", title: "Impostor", description: {}, updated_at: "2026-01-01T00:00:00Z" },
      ];
    }),
  );

  let saved: boolean | undefined;
  await act(async () => {
    saved = await contextCapture.current?.save();
  });

  expect(saved).toBe(false);
  expect(saveProductMock).toHaveBeenCalledOnce();
  expect(screen.getByText("Some content couldn't be loaded")).toBeTruthy();
  expect(screen.getByText("Real lesson")).toBeTruthy();
});

// Pins the per-save description marker. `description_changed` tells the server a
// blank description in the snapshot is a deliberate clear, so clearing it at the
// wrong moment either loses a real clear (cleared too early) or lets a stale tab
// wipe newer copy (never cleared). The safe rule is the one the file already uses
// for the sent snapshot: only the marker THIS request carried is spent.
it("keeps a description clear the seller made while the save was in flight", async () => {
  const product = { ...buildTieredProduct([buildTier("tier-a", "Tier A", [])]), description: "<p>Old copy</p>" };
  const props = buildTieredProps(product);

  const requests: { resolve: (response: SaveProductResponse) => void }[] = [];
  saveProductMock.mockImplementation(() => new Promise<SaveProductResponse>((resolve) => requests.push({ resolve })));

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  let save: Promise<boolean> | undefined;
  act(() => {
    save = contextCapture.current?.save();
  });
  await waitFor(() => expect(saveProductMock).toHaveBeenCalledOnce());
  expect(saveProductMock.mock.calls[0]?.[1]).toMatchObject({ description: "<p>Old copy</p>" });

  // The seller empties the description while the request runs: the clear is not
  // in this request, so the follow-up save must still claim it.
  act(() => contextCapture.current?.updateProduct({ description: "", description_changed: true }));

  await act(async () => {
    requests[0]?.resolve({});
    await save;
  });

  expect(contextCapture.current?.product.description_changed).toBe(true);
});

it("spends a description marker the completed save carried", async () => {
  const product = buildTieredProduct([buildTier("tier-a", "Tier A", [])]);
  const props = buildTieredProps(product);

  const requests: { resolve: (response: SaveProductResponse) => void }[] = [];
  saveProductMock.mockImplementation(() => new Promise<SaveProductResponse>((resolve) => requests.push({ resolve })));

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  act(() => contextCapture.current?.updateProduct({ description: "", description_changed: true }));

  let save: Promise<boolean> | undefined;
  act(() => {
    save = contextCapture.current?.save();
  });
  await waitFor(() => expect(saveProductMock).toHaveBeenCalledOnce());
  expect(saveProductMock.mock.calls[0]?.[1]).toMatchObject({ description_changed: true });

  await act(async () => {
    requests[0]?.resolve({});
    await save;
  });

  expect(contextCapture.current?.product.description_changed).toBe(false);
});

describe("a file removal", () => {
  const savedFile = (id: string): FileEntry => ({
    id,
    display_name: id,
    description: null,
    extension: "PDF",
    file_size: 1024,
    is_pdf: true,
    pdf_stamp_enabled: false,
    hide_kindle_and_read_buttons: false,
    is_streamable: false,
    stream_only: false,
    is_transcoding_in_progress: false,
    url: `https://example.com/${id}.pdf`,
    subtitle_files: [],
    status: { type: "saved" },
    thumbnail: null,
  });
  beforeEach(() => {
    Object.assign(globalThis, { Routes: { download_product_files_path: () => "/download" } });
  });
  const markRemoved = (id: string) =>
    act(() =>
      contextCapture.current?.updateProduct((current) => {
        current.files = markFileRemoved(current.files, id);
      }),
    );
  const sentDeletedFileIds = (call: number) => {
    const sent = cast<Product | undefined>(saveProductMock.mock.calls[call]?.[1]);
    return sent ? buildDeletionOperations(sent).deleted_ids.files : undefined;
  };

  it("is spent by the save that carried it, so a later save states no deletion", async () => {
    const product = { ...buildTieredProduct([]), files: [savedFile("keep"), savedFile("detach")] };
    saveProductMock.mockResolvedValue({} satisfies SaveProductResponse);
    render(<ProductEditPage {...buildTieredProps(product)} />);
    await waitFor(() => expect(contextCapture.current).not.toBeNull());

    markRemoved("detach");
    await act(async () => {
      await contextCapture.current?.save();
    });
    expect(sentDeletedFileIds(0)).toEqual(["detach"]);

    // A deletion restated on every later save would trip the server's stale-deletion refusal as soon
    // as any other edit moved the editor revision, even though there is nothing left to delete.
    await act(async () => {
      await contextCapture.current?.save();
    });
    expect(sentDeletedFileIds(1)).toBeUndefined();
    expect(contextCapture.current?.product.files.map(({ id }) => id)).toEqual(["keep"]);
    expect(contextCapture.current?.deletedFileIds).toEqual(new Set(["detach"]));
  });

  it("drops a file a save deleted from the library, so a pasted block with its url resolves to the file it names", async () => {
    const product = { ...buildTieredProduct([]), files: [savedFile("keep"), savedFile("detach")] };
    const library = [
      ...product.files.map((file) => ({ ...file, attached_product_name: "Product" })),
      { ...savedFile("linked-copy"), url: "https://example.com/detach.pdf", attached_product_name: "Other" },
    ];
    saveProductMock.mockResolvedValue({} satisfies SaveProductResponse);
    render(<ProductEditPage {...buildTieredProps(product)} existing_files={library} />);
    await waitFor(() => expect(contextCapture.current).not.toBeNull());

    markRemoved("detach");
    await act(async () => {
      await contextCapture.current?.save();
    });

    // Another product's copy of the same object: the url alone would match the deleted file listed first.
    const pasted = document.createElement("div");
    pasted.innerHTML = '<file-embed id="linked-copy" url="https://example.com/detach.pdf"></file-embed>';
    const context = contextCapture.current;
    expect(
      context && resolveCopiedFileEmbeds(pasted, context.filesById, context.existingFiles).map(({ id }) => id),
    ).toEqual(["linked-copy"]);
  });

  it("keeps a file restored while the save deleting it ran, so the next save stores it again", async () => {
    const product = { ...buildTieredProduct([]), files: [savedFile("keep"), savedFile("detach")] };
    const library = product.files.map((file) => ({ ...file, attached_product_name: "Product" }));
    const requests: { resolve: (response: SaveProductResponse) => void }[] = [];
    saveProductMock.mockImplementation(() => new Promise<SaveProductResponse>((resolve) => requests.push({ resolve })));
    render(<ProductEditPage {...buildTieredProps(product)} existing_files={library} />);
    await waitFor(() => expect(contextCapture.current).not.toBeNull());

    markRemoved("detach");
    let save: Promise<boolean> | undefined;
    act(() => {
      save = contextCapture.current?.save();
    });
    await waitFor(() => expect(saveProductMock).toHaveBeenCalledOnce());
    // Undo brings the block back while the request runs.
    act(() =>
      contextCapture.current?.updateProduct((current) => {
        current.files = reconcileFileRemovalsWithEmbeds(
          current,
          { deleted: new Set(), inserted: new Set(["detach"]) },
          new Set(),
        );
      }),
    );
    await act(async () => {
      requests[0]?.resolve({});
      await save;
    });

    expect(contextCapture.current?.deletedFileIds).toEqual(new Set());
    expect(contextCapture.current?.existingFiles.map(({ id }) => id)).toEqual(["keep", "detach"]);
    act(() => {
      save = contextCapture.current?.save();
    });
    await waitFor(() => expect(saveProductMock).toHaveBeenCalledTimes(2));
    expect(sentDeletedFileIds(1)).toBeUndefined();
    const sent = cast<Product | undefined>(saveProductMock.mock.calls[1]?.[1]);
    expect(sent?.files.find(({ id }) => id === "detach")?.status).toEqual({ type: "saved" });
    // The server deleted its row, so the next save creates one and must carry the stamp setting.
    expect(
      cast<{ storedFileIds?: ReadonlySet<string> }>(saveProductMock.mock.calls[1]?.[3]).storedFileIds?.has("detach"),
    ).toBe(false);
    await act(async () => {
      requests[1]?.resolve({});
      await save;
    });
  });

  it("of a file this product never saved names nothing to delete", async () => {
    const product = { ...buildTieredProduct([]), files: [savedFile("keep")] };
    saveProductMock.mockResolvedValue({} satisfies SaveProductResponse);
    render(<ProductEditPage {...buildTieredProps(product)} />);
    await waitFor(() => expect(contextCapture.current).not.toBeNull());

    // Picked from another product's files, then its block deleted before any save.
    act(() =>
      contextCapture.current?.updateProduct((current) => {
        current.files = [...current.files, savedFile("from-another-product")];
      }),
    );
    markRemoved("from-another-product");
    await act(async () => {
      await contextCapture.current?.save();
    });

    expect(sentDeletedFileIds(0)).toBeUndefined();
  });

  it("names a file a save stored, but not one that save left out", async () => {
    const product = { ...buildTieredProduct([]), files: [savedFile("keep")] };
    saveProductMock.mockResolvedValueOnce({ file_id_mappings: { "client-upload": "stored-upload" } });
    saveProductMock.mockResolvedValue({} satisfies SaveProductResponse);
    render(<ProductEditPage {...buildTieredProps(product)} />);
    await waitFor(() => expect(contextCapture.current).not.toBeNull());

    // A removal is sent only for a file in the loaded files or sent by a save. The save sends the
    // upload, which a page embeds, and leaves out the library file, which no page embeds.
    act(() =>
      contextCapture.current?.updateProduct((current) => {
        current.files = [...current.files, savedFile("client-upload"), savedFile("from-another-product")];
        current.rich_content = [
          {
            id: "page",
            title: null,
            description: { type: "doc", content: [{ type: "fileEmbed", attrs: { id: "client-upload", uid: "uid" } }] },
            updated_at: "2026-01-01T00:00:00Z",
          },
        ];
      }),
    );
    await act(async () => {
      await contextCapture.current?.save();
    });
    markRemoved("stored-upload");
    markRemoved("from-another-product");
    await act(async () => {
      await contextCapture.current?.save();
    });

    expect(sentDeletedFileIds(1)).toEqual(["stored-upload"]);
    // The id the editor's blocks carry after the first save's mapping.
    expect(contextCapture.current?.deletedFileIds).toEqual(new Set(["stored-upload"]));
  });

  it("names a file a save sent under its own id, which the server keeps without a mapping", async () => {
    const product = { ...buildTieredProduct([]), files: [savedFile("keep")] };
    saveProductMock.mockResolvedValue({} satisfies SaveProductResponse);
    render(<ProductEditPage {...buildTieredProps(product)} />);
    await waitFor(() => expect(contextCapture.current).not.toBeNull());

    // This product's file that another tab added, picked from the library and placed on a page.
    act(() =>
      contextCapture.current?.updateProduct((current) => {
        current.files = [...current.files, savedFile("added-elsewhere")];
        current.rich_content = [
          {
            id: "page",
            title: null,
            description: {
              type: "doc",
              content: [{ type: "fileEmbed", attrs: { id: "added-elsewhere", uid: "uid" } }],
            },
            updated_at: "2026-01-01T00:00:00Z",
          },
        ];
      }),
    );
    await act(async () => {
      await contextCapture.current?.save();
    });
    markRemoved("added-elsewhere");
    await act(async () => {
      await contextCapture.current?.save();
    });

    expect(sentDeletedFileIds(1)).toEqual(["added-elsewhere"]);
  });

  it("is kept when the server skipped file deletions, and sent again by the next save", async () => {
    const product = { ...buildTieredProduct([]), files: [savedFile("keep"), savedFile("detach")] };
    saveProductMock.mockResolvedValueOnce({ file_deletions_skipped: true } satisfies SaveProductResponse);
    saveProductMock.mockResolvedValue({} satisfies SaveProductResponse);
    render(<ProductEditPage {...buildTieredProps(product)} />);
    await waitFor(() => expect(contextCapture.current).not.toBeNull());

    markRemoved("detach");
    await act(async () => {
      await contextCapture.current?.save();
    });
    expect(sentDeletedFileIds(0)).toEqual(["detach"]);

    await act(async () => {
      await contextCapture.current?.save();
    });
    expect(sentDeletedFileIds(1)).toEqual(["detach"]);
    expect(contextCapture.current?.product.files.map(({ id }) => id)).toEqual(["keep"]);
    // Only the second save deleted it.
    expect(contextCapture.current?.deletedFileIds).toEqual(new Set(["detach"]));
  });

  describe("skipped by a save that kept version content", () => {
    const embeddingPage = {
      id: "version-page",
      title: "Version page",
      description: { type: "doc", content: [{ type: "fileEmbed", attrs: { id: "detach", uid: "embed-uid" } }] },
      updated_at: "2026-01-01T00:00:00Z",
    };
    const loadedProduct = (editorRevision: string) => ({
      ...buildTieredProduct([buildTier("tier-a", "Tier A", [embeddingPage])]),
      files: [savedFile("keep"), savedFile("detach")],
      editor_revision: editorRevision,
    });
    const renderLoaded = async (editorRevision: string) => {
      contextCapture.current = null;
      render(<ProductEditPage {...buildTieredProps(loadedProduct(editorRevision))} />);
      await waitFor(() => expect(contextCapture.current).not.toBeNull());
    };
    const removeThenKeepVersionContent = async (response: SaveProductResponse) => {
      const reload = vi.fn();
      vi.stubGlobal("location", { ...window.location, reload });
      await renderLoaded("rev-1");
      markRemoved("detach");
      saveProductMock.mockRejectedValueOnce(
        new HiddenVariantContentConflictError("conflict", [
          { id: "hidden-page", title: "Hidden", variant_name: "Tier A" },
        ]),
      );
      await act(async () => {
        await contextCapture.current?.save();
      });
      saveProductMock.mockResolvedValueOnce(response);
      await act(async () => {
        fireEvent.click(await screen.findByRole("button", { name: /^Keep (?!shared).* content$/u }));
      });
      expect(reload).toHaveBeenCalledOnce();
      expect(sentDeletedFileIds(1)).toEqual(["detach"]);
      cleanup();
      vi.mocked(showAlert).mockClear();
    };
    beforeEach(() => window.sessionStorage.clear());
    afterEach(() => vi.unstubAllGlobals());

    it("is removed again after the reload, and sent by the next save", async () => {
      await removeThenKeepVersionContent({ file_deletions_skipped: true, editor_revision: "rev-2" });

      await renderLoaded("rev-2");

      const reloaded = contextCapture.current?.product;
      expect(reloaded?.files.find(({ id }) => id === "detach")?.status.type).toBe("removed");
      expect(JSON.stringify(reloaded?.variants[0]?.rich_content)).not.toContain("fileEmbed");
      expect(showAlert).toHaveBeenCalledWith(
        "A file you removed is still attached. Save changes to remove it.",
        "warning",
      );
      saveProductMock.mockResolvedValueOnce({} satisfies SaveProductResponse);
      await act(async () => {
        await contextCapture.current?.save();
      });
      expect(sentDeletedFileIds(2)).toEqual(["detach"]);
    });

    it.each([
      ["the product changed after that save", { editor_revision: "rev-2" }, "rev-3"],
      ["that save could not vouch for this tab's snapshot", {}, "rev-2"],
    ])("is left attached when %s", async (_case, revision, reloadedRevision) => {
      await removeThenKeepVersionContent({ file_deletions_skipped: true, ...revision });

      await renderLoaded(reloadedRevision);

      const reloaded = contextCapture.current?.product;
      expect(reloaded?.files.map(({ status }) => status.type)).toEqual(["saved", "saved"]);
      expect(reloaded?.variants[0]?.rich_content).toEqual([embeddingPage]);
      expect(showAlert).toHaveBeenCalledWith(
        "A file you removed is still attached because the product changed since. Remove it again to detach it.",
        "warning",
      );
    });

    it("is not carried over when the save applied it", async () => {
      await removeThenKeepVersionContent({ editor_revision: "rev-2" });

      await renderLoaded("rev-2");

      expect(contextCapture.current?.product.files.map(({ status }) => status.type)).toEqual(["saved", "saved"]);
      expect(showAlert).not.toHaveBeenCalled();
    });
  });

  it("made while a save is in flight is still sent by the next save", async () => {
    const product = { ...buildTieredProduct([]), files: [savedFile("first"), savedFile("second")] };
    const requests: { resolve: (response: SaveProductResponse) => void }[] = [];
    saveProductMock.mockImplementation(() => new Promise<SaveProductResponse>((resolve) => requests.push({ resolve })));
    render(<ProductEditPage {...buildTieredProps(product)} />);
    await waitFor(() => expect(contextCapture.current).not.toBeNull());

    markRemoved("first");
    let save: Promise<boolean> | undefined;
    act(() => {
      save = contextCapture.current?.save();
    });
    await waitFor(() => expect(saveProductMock).toHaveBeenCalledOnce());
    markRemoved("second");
    await act(async () => {
      requests[0]?.resolve({});
      await save;
    });

    act(() => {
      save = contextCapture.current?.save();
    });
    await waitFor(() => expect(saveProductMock).toHaveBeenCalledTimes(2));
    expect(sentDeletedFileIds(1)).toEqual(["second"]);
    await act(async () => {
      requests[1]?.resolve({});
      await save;
    });
  });
});

it("shows an unmarked installment-plan clear refusal inline, keeps the seller's edits, and clears it once a save succeeds", async () => {
  const product = buildTieredProduct([buildTier("tier-a", "Tier A", [])]);
  const props = buildTieredProps(product);
  const message = "This page is out of date, so none of your changes were saved.";

  saveProductMock.mockRejectedValueOnce(
    saveProductError({ error_message: message, error_code: "unmarked_installment_plan_clear_conflict" }),
  );
  saveProductMock.mockResolvedValueOnce({} satisfies SaveProductResponse);
  vi.mocked(showAlert).mockClear();

  render(<ProductEditPage {...props} />);
  await waitFor(() => expect(contextCapture.current).not.toBeNull());

  act(() => contextCapture.current?.updateProduct({ name: "Unsaved name" }));

  let saved: boolean | undefined;
  await act(async () => {
    saved = await contextCapture.current?.save();
  });

  expect(saved).toBe(false);
  const alert = screen.getByRole("alert");
  expect(alert.textContent).toBe(message);
  expect(document.activeElement).toBe(alert);
  expect(screen.queryByRole("dialog")).toBeNull();
  expect(showAlert).not.toHaveBeenCalled();
  expect(contextCapture.current?.product.name).toBe("Unsaved name");

  await act(async () => {
    saved = await contextCapture.current?.save();
  });

  expect(saved).toBe(true);
  expect(saveProductMock.mock.calls[1]?.[1]).toMatchObject({ name: "Unsaved name" });
  expect(screen.queryByRole("alert")).toBeNull();
});

it("keeps content image uploads busy until their CDN URLs resolve", async () => {
  vi.stubGlobal("Routes", new Proxy({}, { get: (_, name: string) => () => `/${name}` }));
  let releaseCdn: ((response: Response) => void) | undefined;
  vi.stubGlobal(
    "fetch",
    () =>
      new Promise<Response>((resolve) => {
        releaseCdn = resolve;
      }),
  );
  try {
    render(<ProductEditPage {...buildTieredProps(buildTieredProduct([]))} />);
    let uploaded: Promise<string> | undefined;
    act(() => {
      uploaded = imageSettingsCapture.current?.onUpload(
        new File(["pixels"], "content.png", { type: "image/png" }),
        "blob:preview",
      );
    });
    expect(imageSettingsCapture.current?.isUploading).toBe(true);
    act(() => {
      imageUploads.pending[0]?.(null, { key: "content-blob" });
    });
    await waitFor(() => expect(releaseCdn).toBeDefined());
    expect(imageSettingsCapture.current?.isUploading).toBe(true);
    await act(async () => {
      releaseCdn?.(
        new Response(JSON.stringify({ url: "https://cdn.example.com/content.png" }), {
          status: 200,
          headers: { "Content-Type": "application/json" },
        }),
      );
      await expect(uploaded).resolves.toBe("https://cdn.example.com/content.png");
    });
    expect(imageSettingsCapture.current?.isUploading).toBe(false);
  } finally {
    vi.unstubAllGlobals();
  }
});

it.each(["upload", "CDN lookup"])(
  "releases content image guards after a failed %s and permits retry",
  async (failure) => {
    vi.stubGlobal("Routes", new Proxy({}, { get: (_, name: string) => () => `/${name}` }));
    const responses: ((response: Response) => void)[] = [];
    vi.stubGlobal(
      "fetch",
      () =>
        new Promise<Response>((resolve) => {
          responses.push(resolve);
        }),
    );
    try {
      render(<ProductEditPage {...buildTieredProps(buildTieredProduct([]))} />);
      let result: Promise<unknown> | undefined;
      act(() => {
        result = imageSettingsCapture.current
          ?.onUpload(new File(["pixels"], "content.png"), "blob:preview")
          ?.catch((error: unknown) => error);
      });
      expect(imageSettingsCapture.current?.isUploading).toBe(true);
      if (failure === "upload") {
        await act(async () => {
          imageUploads.pending.shift()?.(new Error("Upload failed"), { key: "unused" });
          expect(await result).toBeInstanceOf(Error);
        });
      } else {
        act(() => {
          imageUploads.pending.shift()?.(null, { key: "content-blob" });
        });
        await waitFor(() => expect(responses).toHaveLength(1));
        await act(async () => {
          responses.shift()?.(new Response("Unavailable", { status: 500 }));
          expect(await result).toBeInstanceOf(Error);
        });
      }
      expect(imageSettingsCapture.current?.isUploading).toBe(false);
      act(() => {
        result = imageSettingsCapture.current?.onUpload(new File(["pixels"], "retry.png"), "blob:retry");
      });
      expect(imageSettingsCapture.current?.isUploading).toBe(true);
      act(() => {
        imageUploads.pending.shift()?.(null, { key: "retry-blob" });
      });
      await waitFor(() => expect(responses).toHaveLength(1));
      expect(imageSettingsCapture.current?.isUploading).toBe(true);
      await act(async () => {
        responses.shift()?.(
          new Response(JSON.stringify({ url: "https://cdn.example.com/retry.png" }), {
            status: 200,
            headers: { "Content-Type": "application/json" },
          }),
        );
        expect(await result).toBe("https://cdn.example.com/retry.png");
      });
      expect(imageSettingsCapture.current?.isUploading).toBe(false);
    } finally {
      vi.unstubAllGlobals();
    }
  },
);

describe("ProductEditPage thumbnail", () => {
  it("holds an upload in the page's own state, which a tab that mounts again reads", async () => {
    render(<ProductEditPage {...buildTieredProps(buildTieredProduct([]))} />);
    await waitFor(() => expect(contextCapture.current).not.toBeNull());
    expect(contextCapture.current?.thumbnail).toBeNull();

    const uploaded = { guid: "thumb-1", url: "https://cdn.example.com/thumb.png" };
    act(() => contextCapture.current?.setThumbnail(uploaded));

    await waitFor(() => expect(contextCapture.current?.thumbnail).toEqual(uploaded));
  });
});

describe("the Discover gates the page shows", () => {
  it("takes the gates a publish computed over the page-load snapshot", async () => {
    const product = buildTieredProduct([buildTier("tier-a", "Tier A", [])]);
    render(<ProductEditPage {...buildTieredProps(product)} />);
    await waitFor(() => expect(contextCapture.current).not.toBeNull());

    expect(contextCapture.current?.discoverReasons).toEqual({});

    // Publishing flips `Link#alive?`, one of the gates, so the page-load snapshot is wrong the
    // moment the publish lands. The Share tab read `alive: false` on a just-published listing as
    // "This product is deleted".
    act(() =>
      contextCapture.current?.setDiscoverEligibility?.({
        isListedOnDiscover: false,
        discoverReasons: { alive: true, sale_made: false },
      }),
    );

    await waitFor(() => expect(contextCapture.current?.discoverReasons).toEqual({ alive: true, sale_made: false }));
  });
});
