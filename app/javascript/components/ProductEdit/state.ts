import * as React from "react";

import { type MarketingChannel } from "$app/data/marketing_actions";
import { OtherRefundPolicy } from "$app/data/products/other_refund_policies";
import { Thumbnail } from "$app/data/thumbnails";
import { Discount } from "$app/parsers/checkout";
import {
  AssetPreview,
  CustomButtonTextOption,
  FreeTrialDurationUnit,
  ProductLayoutName,
  ProductNativeType,
  RatingsWithPercentages,
} from "$app/parsers/product";
import { assertDefined } from "$app/utils/assert";
import { CurrencyCode } from "$app/utils/currency";
import { Taxonomy } from "$app/utils/discover";
import { RecurrenceId } from "$app/utils/recurringPricing";

import { PublicFile, Seller } from "$app/components/Product";
import type { SoldWith } from "$app/components/Product/SoldWithNotice";
import { PublishSchedule } from "$app/components/PublishScheduleCard";
import { SubtitleFile } from "$app/components/SubtitleList/Row";

import { Page } from "./ContentTab/PageTab";
import { Attribute } from "./ProductTab/AttributesEditor";
import { CircleIntegration } from "./ProductTab/CircleIntegrationEditor";
import { DiscordIntegration } from "./ProductTab/DiscordIntegrationEditor";
import { GoogleCalendarIntegration } from "./ProductTab/GoogleCalendarIntegrationEditor";
import { RefundPolicy } from "./RefundPolicy";

export type Variant = {
  id: string;
  name: string;
  description: string;
  // The variant's snapshot timestamp as served by the server (unset for
  // variants created in this editor session). Echoed back with each save so
  // the server can reject writes built from a stale snapshot (see the
  // server's Product::StaleContentWriteGuard); refreshed from each save
  // response. For a membership tier it covers the tier's prices too, which
  // are stored separately from the tier itself.
  updated_at?: string;
  max_purchase_count: number | null;
  integrations: Record<keyof Product["integrations"], boolean>;
  // Which of this variant's integrations were connected as of the last
  // committed state — the version-scoped twin of Product["loaded_integrations"].
  // Set by the server on load and refreshed after each successful save, so
  // switching one off is recognised as a removal rather than inferred from the
  // checkbox map. Unset for variants created in this session.
  loaded_integrations?: Record<string, boolean>;
  newlyAdded?: boolean;
  rich_content: Page[];
  // Whether the variant has files attached directly (legacy products predating
  // embedded rich-content files). Set by the server; variants created in this
  // editor session leave it unset. Used by the save-time deletion summary to
  // treat file-only variants as content-bearing, matching the server guard.
  has_files?: boolean;
  sales_count_for_inventory?: number;
  active_subscribers_count?: number;
};

export type Version = Variant & {
  price_difference_cents: number | null;
  // Served only when the seller may set it. An omitted value means "unchanged".
  is_printed_edition?: boolean;
};

export type Duration = Variant & {
  duration_in_minutes: number | null;
  price_difference_cents: number | null;
};

export type Availability = {
  id: string;
  start_time: string;
  end_time: string;
  newlyAdded?: boolean;
};

export type WeeklyAvailabilityRule = {
  day_of_week: number;
  start_time: string;
  end_time: string;
};

export type RecurrencePriceValue =
  | { enabled: false; price_cents?: number | null }
  | { enabled: true; price_cents: number | null; suggested_price_cents: number | null };
export type Tier = Variant & {
  customizable_price: boolean;
  apply_price_changes_to_existing_memberships: boolean;
  // Served only when the seller may close tiers. Leave it unset otherwise: the
  // server reads an omitted value as "unchanged", never as "reopen".
  closed_to_new_purchases?: boolean;
  subscription_price_change_effective_date: string | null;
  subscription_price_change_message: string | null;
  recurrence_price_values: {
    [key in RecurrenceId]: RecurrencePriceValue;
  };
};

export type ShippingDestination = {
  country_code: string;
  one_item_rate_cents: number | null;
  multiple_items_rate_cents: number | null;
};

export type CallLimitationInfo = {
  minimum_notice_in_minutes: number | null;
  maximum_calls_per_day: number | null;
};

export type CancellationDiscount = {
  discount: { type: "fixed"; cents: number } | { type: "percent"; percents: number };
  duration_in_billing_cycles: number | null;
};

export type InstallmentPlan = {
  number_of_installments: number;
};

export type OfferCode = {
  id: string;
  code: string;
  name: string;
  discount: Discount;
};

export type TaxonomyAttribute = {
  taxonomy_id: string;
  name: string;
  label: string;
  value_type: "enum" | "boolean" | "number";
  values: string[];
};

export type TaxonomyAttributeValue = string | boolean | number | null;

export type EmailDeliveryState = NonNullable<MarketingChannel["draft"]>["state"];

export type Waitlist = {
  count: number;
  // Set when the seller cannot send emails yet.
  blocked_reason: string | null;
  email: { state: EmailDeliveryState; edit_url: string } | null;
};

export type Product = {
  name: string;
  description: string;
  description_changed?: boolean;
  custom_permalink: string | null;
  price_cents: number;
  suggested_price_cents: number | null;
  customizable_price: boolean;
  eligible_for_installment_plans: boolean;
  allow_installment_plan: boolean;
  installment_plan: InstallmentPlan | null;
  custom_button_text_option: CustomButtonTextOption | null;
  custom_summary: string | null;
  custom_html: string | null;
  custom_view_content_button_text: string | null;
  custom_view_content_button_text_max_length: number;
  custom_receipt_text: string | null;
  custom_receipt_text_max_length: number;
  receipt_upsell_product_id?: string | null;
  receipt_upsell_text?: string | null;
  receipt_upsell: {
    enabled: boolean;
    product_id: string | null;
    text: string | null;
    text_max_length: number;
    options: { id: string; name: string }[];
  };
  custom_failed_payment_text: string | null;
  custom_failed_payment_text_max_length: number;
  custom_attributes: Attribute[];
  taxonomy_attribute_values: Record<string, TaxonomyAttributeValue>;
  inferred_taxonomy_attribute_values: Record<string, TaxonomyAttributeValue>;
  file_attributes: Attribute[];
  max_purchase_count: number | null;
  quantity_enabled: boolean;
  can_enable_quantity: boolean;
  should_show_sales_count: boolean;
  hide_sold_out_variants: boolean;
  // Absent when the seller cannot choose a layout. A save then leaves the stored one alone.
  product_layout?: ProductLayoutName;
  // Absent when the seller cannot limit how the product is sold.
  add_on_only?: boolean;
  waitlist_enabled: boolean;
  exclude_from_search: boolean;
  is_epublication: boolean;
  product_refund_policy_enabled: boolean;
  refund_policy: RefundPolicy;
  is_published: boolean;
  first_published_at: string | null;
  publish_schedule?: PublishSchedule | null;
  can_create_publish_schedule?: boolean;
  free_trial_enabled: boolean;
  free_trial_duration_amount: 1 | null;
  free_trial_duration_unit: FreeTrialDurationUnit | null;
  should_include_last_post: boolean;
  should_show_all_posts: boolean;
  block_access_after_membership_cancellation: boolean;
  duration_in_months: number | null;
  membership_length_choice_enabled?: boolean;
  membership_renews_by_default?: boolean;
  subscription_duration: RecurrenceId | null;
  integrations: {
    discord: DiscordIntegration;
    circle: CircleIntegration;
    google_calendar: GoogleCalendarIntegration;
  };
  covers: AssetPreview[];
  availabilities: Availability[];
  weekly_availability_rules?: WeeklyAvailabilityRule[];
  closed_weekly_dates?: string[];
  section_ids: string[];
  taxonomy_id: string | null;
  tags: string[];
  display_product_reviews: boolean;
  is_adult: boolean;
  discover_fee_per_thousand: number;
  shipping_destinations: ShippingDestination[];
  // Countries this product must not ship to even though a destination covers them. Absent in
  // editor props rendered before exclusions existed; an untouched save keeps it absent.
  shipping_excluded_country_codes?: string[];
  custom_domain: string;
  collaborating_user: Seller | null;
  rich_content: Page[];
  files: FileEntry[];
  has_same_rich_content_for_all_variants: boolean;
  is_multiseat_license: boolean;
  call_limitation_info: CallLimitationInfo | null;
  require_shipping: boolean;
  cancellation_discount: CancellationDiscount | null;
  default_offer_code_id?: string | null;
  default_offer_code: OfferCode | null;
  public_files: PublicFileWithStatus[];
  community_chat_enabled: boolean;
  // External ids of variants / content pages the seller explicitly deleted in
  // this editor session (via the respective confirmation modals). Sent with the
  // save payload so the server can tell an intentional deletion apart from an
  // outdated or blind payload that would otherwise silently wipe content.
  confirmed_removed_variant_ids?: string[];
  confirmed_removed_rich_content_ids?: string[];
  // Server-issued snapshot of which integrations were connected when this
  // editing session loaded. Used to tell "seller unchecked this" apart from
  // "was never on" — see buildDeletionOperations.
  loaded_integrations?: Record<string, boolean>;
  // External ids of version-level pages the seller chose to KEEP in the
  // hidden-content conflict dialog ("Keep version content"). They're hidden
  // from this editor session by the shared-content flag, so they can't appear
  // in the payload — this tells the server their absence is not a deletion.
  preserved_rich_content_ids?: string[];
  // The save contract (gumroad-private#1379).
  //
  // `editor_revision` is the snapshot token the server issued when this editor
  // session loaded. The server compares it per record and refuses to act on a
  // *deletion* built from a snapshot that has moved on — a second tab, or this
  // tab left open while someone else saved. Writes are not gated on it: a stale
  // tab overwriting a title is recoverable, a stale tab deleting a page is not.
  //
  // `deletion_operations` is the ONLY way this client can remove anything.
  // Under the contract an absent or empty collection means "no changes", so
  // omitting a record no longer deletes it — the seller's removals have to be
  // stated explicitly, which is what makes an accidental wipe impossible rather
  // than merely unlikely. Derived from the confirmed-removal lists at send time
  // (see buildDeletionOperations); deliberately not a field on this type, so
  // nothing can pre-set it and outrank them.
  editor_revision?: string | null;
} & (
  | { native_type: "call"; variants: Duration[] }
  | { native_type: "membership"; variants: Tier[] }
  | { native_type: Exclude<ProductNativeType, "call" | "membership">; variants: Version[] }
);

// Tiers don't carry price_difference_cents; the union arm lets a Product of any
// native type pass without a cast.
type PricedVariant = { price_difference_cents?: number | null } | Tier;

export const hasPaidVariantPricing = (product: { variants: PricedVariant[] }) =>
  product.variants.some((variant) => "price_difference_cents" in variant && (variant.price_difference_cents ?? 0) > 0);

// Mirror of Product::Prices#set_customizable_price: a $0 base with no paid variant pricing
// forces PWYW on (a free product needs an amount box); beside a paid version the flag is the
// seller's, the amount box floor being the selected version's total. Coffee/memberships exempt.
export const reconcileCustomizablePrice = (product: {
  native_type: ProductNativeType;
  price_cents: number;
  customizable_price: boolean;
  variants: PricedVariant[];
}): boolean => {
  if (product.native_type === "coffee" || product.native_type === "membership") return product.customizable_price;
  if (product.price_cents === 0 && !hasPaidVariantPricing(product)) return true;
  return product.customizable_price;
};

// The five collections the editor save can destroy, and the only two ways to
// ask for a removal (gumroad-private#1379).
//
//   deleted_ids         — remove exactly these records, nothing else
//   cleared_collections — remove everything the collection held when this
//                         editor session loaded
//
// Neither can be produced by accident: omitting a record, sending `[]`, or
// sending a malformed value all mean "no changes" now. Emptying a collection is
// something the seller has to actually ask for.
export type SaveContractCollection = "rich_content" | "variants" | "files" | "public_files" | "integrations";

export type DeletionOperations = {
  deleted_ids: Partial<Record<SaveContractCollection, string[]>>;
  cleared_collections: SaveContractCollection[];
  // Deletions scoped to ONE version/tier rather than to the product, keyed by
  // that version's id. Version-level integrations live on a join between the
  // version and the integration, so "disconnect Discord from this tier" cannot
  // be expressed as a product-level id: the same integration may legitimately
  // stay connected on a sibling tier. Absent means "no version-scoped
  // deletions", exactly like the product-level lists.
  variant_deleted_ids?: Record<string, Partial<Record<SaveContractCollection, string[]>>>;
};

export type ProfileSection = { id: string; header: string | null; product_names: string[]; default: boolean };
export type ShippingCountry = { code: string; name: string };

export type ContentUpdates = {
  uniquePermalinkOrVariantIds: string[];
} | null;

export const ProductEditContext = React.createContext<{
  id: string;
  product: Product;
  uniquePermalink: string;
  updateProduct: (update: Partial<Product> | ((product: Product) => void)) => void;
  thumbnail: Thumbnail | null;
  setThumbnail: (thumbnail: Thumbnail | null) => void;
  refundPolicies: OtherRefundPolicy[];
  currencyType: CurrencyCode;
  setCurrencyType: (newCurrencyCode: CurrencyCode) => void;
  isListedOnDiscover: boolean;
  // Explicit `| undefined` so a page that took a publish response's gates can spread them even
  // when that response named none (a server older than the fields).
  discoverReasons?: Record<string, boolean> | undefined;
  // The `user_compliant` checklist line needs what the boolean gate cannot say: a review that is
  // open (and why) versus one that has not started, which is the $100 balance bar instead
  // (gumroad-private#5705). Optional so a page loaded from a server that predates them keeps the
  // old copy rather than claiming the review has not begun.
  accountUnderReview?: boolean | undefined;
  riskReviewReason?: string | null | undefined;
  // Publishing flips a Discover gate (`Link#alive?`), so the snapshot these two came from in the
  // page load goes stale on the publish itself. The publish response carries the fresh gates; the
  // page stores them here so the Share tab stops telling a just-published seller the product they
  // published is deleted. Optional: an editor without it keeps its page-load snapshot.
  setDiscoverEligibility?: (eligibility: {
    isListedOnDiscover: boolean;
    // Required-but-possibly-undefined: a response from a server that predates this carries no gates.
    discoverReasons: Record<string, boolean> | undefined;
  }) => void;
  canCloseMembershipTiers: boolean;
  canSetPrintedEditions?: boolean;
  canPrintWithLulu?: boolean;
  isPhysical: boolean;
  profileSections: ProfileSection[];
  taxonomies: Taxonomy[];
  taxonomyAttributes: TaxonomyAttribute[];
  earliestMembershipPriceChangeDate: Date;
  customDomainVerificationStatus: { success: boolean; message: string } | null;
  salesCountForInventory: number;
  successfulSalesCount: number;
  ratings: RatingsWithPercentages;
  seller: Seller;
  // Whether the waitlist is on in the last successful save. The waitlist form only works once it is.
  savedWaitlistEnabled: boolean;
  // The external id the S3 signature endpoint authorizes, so uploads are keyed under the
  // account doing the editing rather than under `seller` (the product owner).
  currentSellerExternalId: string;
  existingFiles: ExistingFileEntry[];
  setExistingFiles: React.Dispatch<React.SetStateAction<ExistingFileEntry[]>>;
  awsKey: string;
  s3Url: string;
  availableCountries: ShippingCountry[];
  saving: boolean;
  // A save may have reached the server but this page cannot save again safely until it reloads.
  saveBlocked: boolean;
  // Resolves true only when the save request actually succeeded (false on
  // request failure or when the seller cancels the deletion confirmation) —
  // callers chaining navigation on save() must check it before proceeding.
  save: () => Promise<boolean>;
  // Client-generated id → canonical server id, accumulated separately by
  // record type. Variant and page external ids can collide because both encode
  // a numeric database id, so a shared map cannot safely follow mapping chains.
  variantIdMappings: Record<string, string>;
  richContentIdMappings: Record<string, string>;
  fileIdMappings: Record<string, string>;
  // Canonical page id → file ids removed by the last successful save. The
  // content tab uses this one-shot response signal to reconcile its mounted
  // TipTap document; changing product state alone does not update that editor.
  richContentRemovedFileEmbedIds: Record<string, string[]>;
  // Files a save deleted this session. Undo can bring their blocks back, and nothing would render them.
  deletedFileIds: ReadonlySet<string>;
  googleClientId: string;
  seller_refund_policy_enabled: boolean;
  seller_refund_policy: Pick<RefundPolicy, "title" | "fine_print">;
  cancellationDiscountsEnabled: boolean;
  // The sender line receipt emails actually go out with (mirrors CustomerMailer#receipt),
  // shown in the Receipt tab's email-style preview chrome.
  receiptEmailFrom: string;
  priceCheckerEnabled: boolean;
  pdfReaderControlsEnabled?: boolean;
  membershipLengthChoiceAvailable?: boolean;
  hideWishlistButton?: boolean;
  descriptionImageGalleryEnabled?: boolean;
  mediaEmbedDisplaySettingsEnabled?: boolean;
  soldWith?: SoldWith | undefined;
  webBuildPlayerEnabled: boolean;
  hasWebBuilds: boolean;
  customHtmlPagesEnabled: boolean;
  autoMarketingEnabled: boolean;
  // Null until someone confirms a signup.
  waitlist: Waitlist | null;
  // Hostnames this seller controls (their subdomain, their live custom domain).
  // The landing-page preview only follows a navigation request from the
  // sandboxed seller HTML when the destination is one of these.
  customHtmlStoreHostnames: string[];
  // Gumroad's own global nav destinations (My Downloads, cart) that the preview
  // will follow on an exact-path match, and the hosts they may appear on.
  customHtmlGlobalNavHosts: string[];
  customHtmlGlobalNavPaths: string[];
  contentUpdates: ContentUpdates;
  setContentUpdates: React.Dispatch<React.SetStateAction<ContentUpdates>>;
  // A web app zip or a book PDF is uploading outside the product's files, which the layout guards like the editor's own files.
  webAppUploading: boolean;
  setWebAppUploading: React.Dispatch<React.SetStateAction<boolean>>;
  filesById: Map<string, FileEntry>;
  aiGenerated: boolean;
  // Detail names this seller has used on their other products, offered as suggestions in the
  // Additional details name field.
  customAttributeNameSuggestions: string[];
} | null>(null);
export const useProductEditContext = () => assertDefined(React.useContext(ProductEditContext));

// The live build's zip is in the content as a file row, which carries the History button. Before the first
// version is made live, or once the seller removes that row (even before saving), the Content tab offers the
// history instead. Pages hold the editor's current content, so the row's removal shows here at once.
export const hasLiveBuildFile = (product: Pick<Product, "files" | "rich_content" | "variants">) => {
  const live = product.files.find((file) => file.web_build?.status === "live");
  if (!live) return false;
  const pages = [...product.rich_content, ...product.variants.flatMap((variant) => variant.rich_content)];
  return JSON.stringify(pages.map((page) => page.description)).includes(JSON.stringify(live.id));
};

const isUploadingFile = (file: FileEntry | SubtitleFile) =>
  file.status.type === "unsaved" && file.status.uploadStatus.type === "uploading";
// Save sends a file that is still uploading before its object exists, so it waits while this is true.
export const filesAreUploading = (product: Pick<Product, "files" | "public_files">) =>
  product.public_files.some((f) => f.status?.type === "unsaved" && f.status.uploadStatus.type === "uploading") ||
  product.files.some(
    (file) =>
      isUploadingFile(file) ||
      file.subtitle_files.some(isUploadingFile) ||
      // A failed file is left out of the save, so its thumbnail does not hold Save.
      (file.thumbnail?.status.type === "uploading" &&
        !(file.status.type === "unsaved" && file.status.uploadStatus.type === "failed")),
  );

//TODO: clean up this legacy file state
type UploadProgress = { percent: number; bitrate: number };

type FileStatus =
  | { type: "saved" }
  | { type: "existing" }
  | { type: "dropbox"; externalId: string; uploadState: string }
  | {
      type: "unsaved";
      uploadStatus:
        | { type: "uploaded" }
        | { type: "uploading"; progress: UploadProgress }
        // A terminal uploader error. A failure variant rather than a removal so the
        // row can say what failed and stay out of the save.
        | { type: "failed" };
      url: string;
    };

export type FileEntry = {
  display_name: string;
  description: string | null;
  extension: string | null;
  file_size: null | number;
  is_pdf: boolean;
  pdf_stamp_enabled: boolean;
  pdf_stamp_changed?: boolean;
  hide_kindle_and_read_buttons: boolean;
  copy_word_limit?: number | null;
  print_limit?: "current_page" | "none" | null;
  is_streamable: boolean;
  // Downloads-off eligibility from the server; absent on a file the editor just built, which judges
  // itself until it is saved. See ProductFile#can_disable_downloads?.
  can_disable_downloads?: boolean;
  // Set on the zip a promoted web build put in the content, so the row can be labelled as a build
  // rather than looking like a hand-uploaded file. See ProductFile#web_build_summary.
  web_build?: {
    number: number;
    status: string;
    deployed_at: string;
    playable: boolean;
    version_history: boolean;
  } | null;
  stream_only: boolean;
  is_transcoding_in_progress: boolean;
  // Pixel dimensions of the video, when we know them, so the editor's preview
  // frame can match the file's real shape instead of assuming 16:9. Null for
  // non-video files and for older uploads whose dimensions were never recorded.
  width?: number | null;
  height?: number | null;
  id: string; // id is either server ID or, in case of unsaved dropbox files, `drop_[external_id]`
  url: string | null;
  isbn?: string | null;
  subtitle_files: SubtitleFile[];
  status: FileStatus | { type: "removed"; previousStatus: FileStatus };
  thumbnail: ThumbnailFile | null;
};

export type PublicFileWithStatus = PublicFile & { status?: FileStatus };

export type ExistingFileEntry = FileEntry & { attached_product_name: string | null };

export type ThumbnailFile = {
  url: string;
  signed_id: string;
  // "uploading" holds Save until a thumbnail the editor generated has its signed_id.
  status: { type: "saved" } | { type: "existing" } | { type: "unsaved" } | { type: "uploading" };
};
