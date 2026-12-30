import type { BuyerLocalPricing } from "$app/utils/buyerLocalPricing";
import { CurrencyCode } from "$app/utils/currency";
import { isOneOf } from "$app/utils/guards";
import { RecurrenceId } from "$app/utils/recurringPricing";

export type AssetPreview = {
  type: "video" | "image" | "unsplash" | "oembed"; // Creating new Unsplash previews is deprecated
  filetype: string | null;
  id: string;
  url: string;
  original_url: string;
  thumbnail: string | null;
  width: number | null;
  height: number | null;
  native_width: number | null;
  native_height: number | null;
};

const productServiceTypes = ["commission", "call", "coffee"] as const;
export type ProductServiceType = (typeof productServiceTypes)[number];

const productNativeTypes = [
  "digital",
  "course",
  "ebook",
  "newsletter",
  "membership",
  "podcast",
  "audiobook",
  "physical",
  "bundle",
  ...productServiceTypes,
] as const;
export type ProductNativeType = (typeof productNativeTypes)[number];

export const isProductNativeType = (value: unknown): value is ProductNativeType => isOneOf(value, productNativeTypes);

// Mirrors Link::PRODUCT_LAYOUT_CHOICES.
export type ProductLayoutName = "classic" | "side" | "centered";

export type Ratings = { count: number; average: number };

export type RatingsWithPercentages = Ratings & { percentages: Tuple<number, 5> };

export type BuyerCurrencyDisplay = {
  product_id: string;
  buyer_currency_shown: string;
  product_currency: CurrencyCode;
  buyer_local_price_cents: number | null;
  rate: number | null;
  display_mode: "buyer_local" | "default";
};

export type CardProduct = {
  id: string;
  permalink: string;
  name: string;
  seller: { id: string; name: string; profile_url: string; avatar_url: string | null; is_verified: boolean } | null;
  ratings: Ratings | null;
  price_cents: number;
  original_price_cents?: number;
  sale_label?: string;
  currency_code: CurrencyCode;
  buyer_currency?: string;
  buyer_local_currency_rate?: number;
  buyer_local_currency_subunit_to_unit?: number;
  buyer_local_price_cents?: number;
  buyer_local_original_price_cents?: number;
  buyer_local_pricing?: BuyerLocalPricing;
  buyer_currency_display?: BuyerCurrencyDisplay;
  thumbnail_url: string | null;
  native_type: ProductNativeType;
  url: string;
  is_pay_what_you_want: boolean;
  quantity_remaining: number | null;
  is_sales_limited: boolean;
  duration_in_months: number | null;
  recurrence: RecurrenceId | null;
  description?: string;
  co_purchase?: boolean;
};

export type AnalyticsData = {
  google_analytics_id: string | null;
  facebook_pixel_id: string | null;
  tiktok_pixel_id: string | null;
  free_sales: boolean;
  facebook_add_to_cart?: boolean;
};

export type FreeTrialDurationUnit = "month" | "hour" | "week";
export type FreeTrialDuration = { amount: number; unit: FreeTrialDurationUnit };
export type FreeTrial = { duration: FreeTrialDuration };

export type CustomFieldDescriptor = {
  id: string;
  type: "text" | "terms" | "checkbox";
  name: string;
  required: boolean;
  collect_per_product: boolean;
};

export const SORT_KEYS = [
  "default",
  "newest",
  "hot_and_new",
  "highest_rated",
  "most_reviewed",
  "price_asc",
  "price_desc",
] as const;
export type SortKey = (typeof SORT_KEYS)[number];
export const PROFILE_SORT_KEYS = [
  "page_layout",
  "newest",
  "highest_rated",
  "most_reviewed",
  "price_asc",
  "price_desc",
] as const;
export type ProfileSortKey = (typeof PROFILE_SORT_KEYS)[number];

export const COMMISSION_DEPOSIT_PROPORTION = 0.5;

export const CUSTOM_BUTTON_TEXT_OPTIONS = ["i_want_this_prompt", "buy_this_prompt", "pay_prompt"] as const;
export const COFFEE_CUSTOM_BUTTON_TEXT_OPTIONS = ["donate_prompt", "support_prompt", "tip_prompt"] as const;

export type CustomButtonTextOption =
  | (typeof CUSTOM_BUTTON_TEXT_OPTIONS)[number]
  | (typeof COFFEE_CUSTOM_BUTTON_TEXT_OPTIONS)[number];
