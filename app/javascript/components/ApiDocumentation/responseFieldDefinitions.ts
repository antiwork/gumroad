import { FieldDefinition } from "./ApiResponseFields";

export const COVER_FIELDS: FieldDefinition[] = [
  { name: "id", type: "string", description: "Unique identifier for the cover" },
  {
    name: "url",
    type: "string",
    description: "Display URL (retina variant for non-GIF images; original URL for GIFs, videos, and oEmbed covers)",
  },
  { name: "original_url", type: "string", description: "URL of the original uploaded asset" },
  {
    name: "thumbnail",
    type: "string | null",
    description: "Thumbnail URL for oEmbed covers; null otherwise",
  },
  { name: "type", type: "string", description: 'One of "image", "video", "oembed", or "unsplash"' },
  { name: "filetype", type: "string | null", description: "File extension; null when no file is attached" },
  { name: "width", type: "number", description: "Display width in pixels" },
  { name: "height", type: "number", description: "Display height in pixels" },
  { name: "native_width", type: "number", description: "Intrinsic width of the source asset in pixels" },
  { name: "native_height", type: "number", description: "Intrinsic height of the source asset in pixels" },
];

export const CATEGORY_FIELDS: FieldDefinition[] = [
  { name: "id", type: "number", description: "Numeric category ID accepted by taxonomy_id" },
  { name: "name", type: "string", description: 'Short category slug (e.g. "figma")' },
  { name: "label", type: "string", description: 'Human-readable category label (e.g. "Figma")' },
  {
    name: "path",
    type: "string",
    description: 'Full category path accepted by category (e.g. "design/ui-and-web/figma")',
  },
  {
    name: "parent_id",
    type: "number | null",
    description: "Numeric ID of the parent category; null for root categories",
  },
];

export const THUMBNAIL_FIELDS: FieldDefinition[] = [
  { name: "url", type: "string", description: "CDN URL of the product thumbnail image" },
  { name: "guid", type: "string", description: "Unique identifier for the thumbnail" },
];

const PRODUCT_VARIANT_FIELDS: FieldDefinition[] = [
  { name: "title", type: "string", description: 'Variant category title (e.g. "Tier")' },
  {
    name: "options",
    type: "array",
    description: "Options within this variant category",
    children: [
      { name: "name", type: "string", description: "Option name" },
      {
        name: "price_difference",
        type: "number | null",
        description:
          "Price difference in cents from the base price (0 for membership tiers, whose prices are set via recurrence_prices)",
      },
      {
        name: "purchasing_power_parity_prices",
        type: "object | null",
        description:
          "PPP-adjusted prices for this option, computed from the base price plus price_difference; null for options whose price_difference is null",
        condition: "present when the seller has purchasing power parity enabled and the product has not opted out",
      },
      { name: "is_pay_what_you_want", type: "boolean", description: "Whether this option is pay-what-you-want" },
      { name: "url", type: "null", description: "Deprecated, always null" },
      {
        name: "recurrence_prices",
        type: "object | null",
        description: "Prices per recurrence interval",
        condition: "present for membership products; otherwise null",
        children: [
          { name: "price_cents", type: "number", description: "Price in cents for this recurrence" },
          {
            name: "suggested_price_cents",
            type: "number | null",
            description: "Suggested price in cents",
            condition: "may return a number if is_pay_what_you_want is true",
          },
          {
            name: "purchasing_power_parity_prices",
            type: "object",
            description: "PPP-adjusted prices for this recurrence",
            condition: "present when the seller has purchasing power parity enabled and the product has not opted out",
          },
        ],
      },
      {
        name: "rich_content",
        type: "array",
        description: "Per-variant rich content pages",
        condition: "omitted from GET /v2/products list responses",
      },
    ],
  },
];

const SHARED_PRODUCT_FIELDS: FieldDefinition[] = [
  { name: "custom_permalink", type: "string | null", description: "Custom URL slug for the product" },
  {
    name: "custom_receipt",
    type: "string | null",
    description:
      "Deprecated legacy receipt text field. Receipt text saved in the product editor is returned in custom_receipt_text instead",
  },
  { name: "custom_receipt_text", type: "string | null", description: "Message shown on the buyer's receipt" },
  {
    name: "custom_view_content_button_text",
    type: "string | null",
    description: "Text on the receipt's button that opens the product",
  },
  { name: "custom_summary", type: "string | null", description: "Custom summary shown to buyers" },
  { name: "custom_html", type: "string | null", description: "Custom landing page HTML for the product" },
  {
    name: "custom_fields",
    type: "array",
    description: "Combined list of the seller's global checkout custom fields and the product's own custom fields",
  },
  {
    name: "additional_details",
    type: "array",
    description:
      "Name and value rows shown under Additional details on the product page, in display order; rows with neither a name nor a value are left out",
  },
  { name: "customizable_price", type: "boolean | null", description: "Whether pay-what-you-want pricing is enabled" },
  { name: "description", type: "string | null", description: "Product description" },
  { name: "deleted", type: "boolean", description: "Whether the product has been deleted" },
  { name: "max_purchase_count", type: "number | null", description: "Maximum number of purchases allowed" },
  { name: "name", type: "string", description: "Product name" },
  { name: "preview_url", type: "string | null", description: "URL of the product preview" },
  { name: "require_shipping", type: "boolean", description: "Whether shipping info is required" },
  { name: "subscription_duration", type: "string | null", description: "Subscription billing interval" },
  { name: "published", type: "boolean", description: "Whether the product is published" },
  { name: "url", type: "null", description: "Deprecated, always null" },
  { name: "id", type: "string", description: "Unique identifier for the product" },
  { name: "price", type: "number", description: "Price in cents" },
  {
    name: "purchasing_power_parity_prices",
    type: "object",
    description: "Country-code-keyed prices adjusted for purchasing power parity",
    condition: "present when the seller has purchasing power parity enabled and the product has not opted out",
  },
  { name: "currency", type: "string", description: 'ISO currency code (e.g. "usd")' },
  { name: "taxonomy_id", type: "number | null", description: "Numeric category ID" },
  { name: "category", type: "string | null", description: "Full category path" },
  { name: "category_label", type: "string | null", description: "Human-readable category label" },
  { name: "short_url", type: "string", description: "Short Gumroad URL for the product" },
  { name: "thumbnail_url", type: "string | null", description: "URL of the product thumbnail image" },
  {
    name: "covers",
    type: "array",
    description: "Covers for the product, in display order",
    children: COVER_FIELDS,
  },
  {
    name: "main_cover_id",
    type: "string | null",
    description: "ID of the first cover in display order; null when the product has no covers",
  },
  { name: "tags", type: "array", description: "Tags associated with the product" },
  { name: "formatted_price", type: "string", description: "Human-readable formatted price" },
  {
    name: "file_info",
    type: "object",
    description:
      'Legacy single-file metadata; returns {} for products with 0 or 2+ files. For complete file state, fetch the product via GET /v2/products/:id and read the "files" array (not returned by GET /v2/products).',
  },
  {
    name: "bundle_products",
    type: "array",
    description: "Items contained in a bundle product; empty for non-bundle products",
    children: [
      { name: "product_id", type: "string", description: "External ID of the included product" },
      { name: "variant_id", type: "string | null", description: "External ID of the selected variant, if any" },
      { name: "quantity", type: "number", description: "Quantity of this item in the bundle" },
      { name: "position", type: "number", description: "Order of this item within the bundle" },
    ],
  },
  {
    name: "sales_count",
    type: "number",
    description: "Total number of sales",
    condition: "available with the 'view_sales' or 'account' scope",
  },
  {
    name: "sales_usd_cents",
    type: "number",
    description: "Total revenue in USD cents",
    condition: "available with the 'view_sales' or 'account' scope",
  },
  { name: "is_tiered_membership", type: "boolean", description: "Whether this is a tiered membership product" },
  {
    name: "recurrences",
    type: "array | null",
    description: "Available subscription durations",
    condition: "present when is_tiered_membership is true; otherwise null",
  },
  {
    name: "is_preorder",
    type: "boolean",
    description: "Whether the product is a preorder",
    condition: "present only for preorder products",
  },
  {
    name: "is_in_preorder_state",
    type: "boolean",
    description: "Whether the preorder has not yet been released",
    condition: "present only for preorder products",
  },
  {
    name: "release_at",
    type: "string",
    description: "Preorder release timestamp",
    condition: "present only for preorder products",
  },
  {
    name: "custom_delivery_url",
    type: "null",
    description: "Deprecated, always null",
    condition: "present only with the 'view_sales' or 'account' scope",
  },
];

export const PRODUCT_LIST_FIELDS: FieldDefinition[] = [
  ...SHARED_PRODUCT_FIELDS,
  {
    name: "variants",
    type: "array",
    description: "Variant categories and their options",
    children: PRODUCT_VARIANT_FIELDS,
  },
];

export const PRODUCT_FIELDS: FieldDefinition[] = [
  ...SHARED_PRODUCT_FIELDS,
  {
    name: "refund_policy",
    type: "object",
    description: "Product-level refund policy override state",
    children: [
      {
        name: "refund_period",
        type: "string",
        description: '"inherit" when the product uses the account default; otherwise "none", "7", "14", "30", or "183"',
      },
      {
        name: "title",
        type: "string | null",
        description: "Display title derived from the refund period; null when inherited",
      },
      {
        name: "fine_print",
        type: "string | null",
        description: "Fine print of the product-level policy; null when inherited",
      },
      {
        name: "inherited",
        type: "boolean",
        description: "Whether the product inherits the account-level refund policy",
      },
    ],
  },
  { name: "rich_content", type: "array", description: "Product-level rich content pages" },
  {
    name: "has_same_rich_content_for_all_variants",
    type: "boolean",
    description: "Whether all variants share the product-level rich content",
  },
  {
    name: "files",
    type: "array",
    description:
      "Files attached to the product. Files whose backing S3 object is missing are omitted from the response.",
    children: [
      { name: "id", type: "string", description: "External ID of the file" },
      { name: "name", type: "string | null", description: "Display name of the file" },
      { name: "size", type: "number | null", description: "File size in bytes" },
      {
        name: "url",
        type: "string",
        description: 'Signed download URL for uploaded files; raw URL for external-link files (filetype: "link")',
      },
      { name: "filetype", type: "string", description: 'File extension (e.g. "pdf") or "link" for external URLs' },
      { name: "filegroup", type: "string", description: 'Group classification (e.g. "audio", "video", "document")' },
      {
        name: "stream_only",
        type: "boolean",
        description:
          "True when downloads are disabled for this file and the buyer opens it in the player or in-browser reader instead",
      },
    ],
  },
  {
    name: "variants",
    type: "array",
    description: "Variant categories and their options",
    children: PRODUCT_VARIANT_FIELDS,
  },
];

export const SALE_FIELDS: FieldDefinition[] = [
  { name: "id", type: "string", description: "Unique identifier for the sale" },
  { name: "email", type: "string", description: "Email address of the buyer" },
  { name: "seller_id", type: "string", description: "Unique identifier of the seller" },
  { name: "timestamp", type: "string", description: "Human-readable relative time of the sale" },
  { name: "daystamp", type: "string", description: "Human-readable date and time of the sale" },
  { name: "created_at", type: "string", description: "ISO 8601 timestamp of when the sale was created" },
  { name: "product_name", type: "string", description: "Name of the purchased product" },
  { name: "product_has_variants", type: "boolean", description: "Whether the product has variants" },
  {
    name: "price",
    type: "number",
    description:
      "Price paid in cents, without the tax Gumroad collects. To check that a buyer paid the listed price, compare price_including_listed_tax_cents, not price",
  },
  {
    name: "price_including_listed_tax_cents",
    type: "number",
    description:
      "Price plus any tax that was inside the listed price, in USD cents. Still counts that tax if a business gave a valid tax ID and was not charged it. Equal to price when tax was added on top",
  },
  { name: "gumroad_fee", type: "number", description: "Gumroad fee in cents" },
  {
    name: "tip_cents",
    type: "number",
    description: "Tip amount in USD cents",
    condition: "omitted when no tip was paid",
  },
  { name: "tax_cents", type: "number", description: "Tax amount in cents" },
  { name: "shipping_cents", type: "number", description: "Shipping amount in cents" },
  {
    name: "tax_label",
    type: "string",
    description:
      'Tax type label naming the tax the way the buyer\'s country does, such as "VAT", "GST", "CT", "Service tax", or "Sales tax"',
    condition: "omitted when no tax label applies",
  },
  {
    name: "tax_included_in_price",
    type: "boolean",
    description: "Whether the price the buyer saw included the tax",
    condition: "omitted when the purchase was not taxable",
  },
  {
    name: "payment_processor",
    type: "string",
    description: 'Payment processor for processor-specific fields, either "paypal" or "stripe_connect"',
    condition: "omitted for other processors",
  },
  {
    name: "processor_transaction_id",
    type: "string",
    description: "Processor transaction ID for PayPal marketplace and Stripe Connect sales",
    condition: "omitted when unavailable",
  },
  {
    name: "processor_fee_cents",
    type: "number",
    description: "Processor fee in cents for PayPal marketplace and Stripe Connect sales",
    condition: "omitted when unavailable",
  },
  {
    name: "processor_fee_currency",
    type: "string",
    description: "Currency for the processor fee",
    condition: "omitted when unavailable",
  },
  { name: "access_revoked", type: "boolean", description: "Whether access to the purchase has been revoked" },
  {
    name: "preorder_authorization_time",
    type: "string",
    description: "Timestamp of the pre-order authorization",
    condition: "present only for pre-order charges",
  },
  { name: "variants_price_cents", type: "number", description: "Additional variant price in cents" },
  {
    name: "review",
    type: "string",
    description: "Review message left by the buyer",
    condition: "omitted when no review message exists",
  },
  {
    name: "cancellation_date",
    type: "string",
    description: "Timestamp when the buyer requested subscription cancellation",
    condition: "present only for cancelled subscriptions",
  },
  {
    name: "subscription_end_date",
    type: "string",
    description: "Date when the subscription ended or is scheduled to end",
    condition: "present only for ended or scheduled subscriptions",
  },
  {
    name: "sent_abandoned_cart_email",
    type: "boolean",
    description: "Whether the purchase was associated with a sent abandoned cart email",
  },
  {
    name: "utm_source",
    type: "string",
    description: "UTM source for the purchase",
    condition: "omitted when the purchase was not driven by a UTM link",
  },
  {
    name: "utm_medium",
    type: "string",
    description: "UTM medium for the purchase",
    condition: "omitted when the purchase was not driven by a UTM link",
  },
  {
    name: "utm_campaign",
    type: "string",
    description: "UTM campaign for the purchase",
    condition: "omitted when the purchase was not driven by a UTM link",
  },
  {
    name: "utm_term",
    type: "string",
    description: "UTM term for the purchase",
    condition: "omitted when the purchase was not driven by a UTM link",
  },
  {
    name: "utm_content",
    type: "string",
    description: "UTM content for the purchase",
    condition: "omitted when the purchase was not driven by a UTM link",
  },
  { name: "subscription_duration", type: "string | null", description: "Subscription billing interval if applicable" },
  {
    name: "buyer_presentment",
    type: "object",
    description:
      "What the buyer was actually charged when the sale was charged in their local currency. All amounts are in `currency`'s minor units (cents for most currencies; whole units for zero-decimal currencies such as JPY, where 1441 means ¥1,441), not seller revenue — canonical fields like `price` keep their USD accounting meaning.",
    condition: "omitted when the buyer was charged in Gumroad's canonical currency (most sales)",
    children: [
      { name: "currency", type: "string", description: 'Buyer currency code (e.g. "cad")' },
      { name: "price_cents", type: "number", description: "Product price in buyer-currency minor units" },
      { name: "tip_cents", type: "number", description: "Tip in buyer-currency minor units" },
      { name: "seller_tax_cents", type: "number", description: "Seller-remitted tax in buyer-currency minor units" },
      { name: "gumroad_tax_cents", type: "number", description: "Gumroad-remitted tax in buyer-currency minor units" },
      { name: "shipping_cents", type: "number", description: "Shipping in buyer-currency minor units" },
      { name: "total_cents", type: "number", description: "Total charged to the buyer in buyer-currency minor units" },
      {
        name: "fx_rate",
        type: "string | null",
        description:
          "Exchange rate used for the charge: USD per 1 unit of `currency` (canonical USD amounts were divided by this rate to produce the buyer-currency amounts, so the rate is below 1 when the buyer currency is weaker than USD). A decimal string to avoid float precision loss; null when no rate was recorded for the charge.",
      },
      {
        name: "refunded_cents",
        type: "number",
        description:
          "Amount returned to the buyer so far, in buyer-currency minor units. Summed from the buyer-currency amounts snapshotted on each effective refund; refunds recorded without a buyer-currency snapshot contribute 0 (their canonical USD amounts still appear in the top-level refund fields).",
      },
    ],
  },
  { name: "formatted_display_price", type: "string", description: "Human-readable display price" },
  { name: "formatted_total_price", type: "string", description: "Human-readable total price" },
  { name: "currency_symbol", type: "string", description: 'Currency symbol (e.g. "$")' },
  {
    name: "currency",
    type: "string",
    description:
      'ISO code of the currency the sale is denominated in (e.g. "usd", "jpy"). This is the currency `amount_cents` is read in when refunding, so it also tells you how many minor units an amount has — JPY has none, so `amount_cents=25` refunds ¥25.',
  },
  {
    name: "amount_refundable_in_currency",
    type: "string",
    description: "Amount still refundable in the sale's currency",
  },
  { name: "product_id", type: "string", description: "Unique identifier of the product" },
  { name: "product_permalink", type: "string", description: "Short permalink for the product" },
  { name: "partially_refunded", type: "boolean", description: "Whether the sale has been partially refunded" },
  { name: "chargedback", type: "boolean", description: "Whether a chargeback was filed" },
  { name: "purchase_email", type: "string", description: "Email used for the purchase" },
  { name: "zip_code", type: "string", description: "Buyer's ZIP/postal code" },
  { name: "paid", type: "boolean", description: "Whether payment was collected" },
  { name: "has_variants", type: "boolean", description: "Whether the purchase included variants" },
  { name: "variants", type: "object", description: "Key-value map of variant category names to selected options" },
  { name: "variants_and_quantity", type: "string", description: "Formatted string of selected variants and quantity" },
  { name: "has_custom_fields", type: "boolean", description: "Whether custom fields were provided" },
  { name: "custom_fields", type: "object", description: "Key-value map of custom field names to values" },
  { name: "order_id", type: "number", description: "Numeric order identifier" },
  {
    name: "checkout_id",
    type: "string",
    description: "Identifier shared by every sale from the same checkout",
    condition: "omitted when the sale did not come from a checkout, such as a membership renewal",
  },
  { name: "is_product_physical", type: "boolean", description: "Whether the product requires shipping" },
  { name: "purchaser_id", type: "string", description: "Unique identifier of the purchaser" },
  { name: "is_recurring_billing", type: "boolean", description: "Whether this is a recurring subscription charge" },
  { name: "can_contact", type: "boolean", description: "Whether the seller can contact the buyer" },
  { name: "is_following", type: "boolean", description: "Whether the buyer is following the seller" },
  { name: "disputed", type: "boolean", description: "Whether a dispute has been filed" },
  { name: "dispute_won", type: "boolean", description: "Whether the dispute was won by the seller" },
  { name: "is_additional_contribution", type: "boolean", description: "Whether this is an additional contribution" },
  { name: "discover_fee_charged", type: "boolean", description: "Whether a Gumroad Discover fee was charged" },
  { name: "is_gift_sender_purchase", type: "boolean", description: "Whether this purchase was sent as a gift" },
  { name: "is_gift_receiver_purchase", type: "boolean", description: "Whether this purchase was received as a gift" },
  { name: "referrer", type: "string", description: 'Referrer URL or "direct"' },
  {
    name: "card",
    type: "object",
    description: "Payment card details",
    children: [
      { name: "visual", type: "string | null", description: 'Masked card number (e.g. "**** **** **** 4242")' },
      { name: "type", type: "string | null", description: 'Card type (e.g. "visa", "mastercard")' },
    ],
  },
  { name: "product_rating", type: "number | null", description: "Rating given by the buyer" },
  { name: "reviews_count", type: "number", description: "Number of reviews on the product" },
  { name: "average_rating", type: "number", description: "Average rating of the product" },
  { name: "subscription_id", type: "string | null", description: "Subscription identifier if applicable" },
  { name: "cancelled", type: "boolean", description: "Whether the subscription was cancelled" },
  { name: "ended", type: "boolean", description: "Whether the subscription has ended" },
  { name: "recurring_charge", type: "boolean", description: "Whether this is a recurring charge" },
  { name: "license_key", type: "string", description: "License key for the purchase" },
  { name: "license_id", type: "string", description: "Unique identifier of the license" },
  { name: "license_disabled", type: "boolean", description: "Whether the license has been disabled" },
  { name: "license_uses", type: "number", description: "Number of times the license key has been activated/verified" },
  {
    name: "affiliate",
    type: "object | null",
    description: "Affiliate details if the sale was referred",
    children: [
      { name: "email", type: "string", description: "Affiliate's email address" },
      { name: "amount", type: "string", description: "Formatted affiliate commission amount" },
    ],
  },
  {
    name: "offer_code",
    type: "object | null",
    description: "Offer code used for the purchase",
    children: [
      { name: "code", type: "string", description: "Offer code string" },
      { name: "name", type: "string", description: "Offer code name (same as code)" },
      { name: "displayed_amount_off", type: "string", description: 'Formatted discount amount (e.g. "50%")' },
    ],
  },
  { name: "quantity", type: "number", description: "Number of units purchased" },
];

const DEVICE_LIMIT_CONDITION = "only when the product limits devices";

export const LICENSE_DEVICE_FIELDS: FieldDefinition[] = [
  {
    name: "device_count",
    type: "number",
    description: "How many devices use this license now",
    condition: DEVICE_LIMIT_CONDITION,
  },
  {
    name: "device_limit",
    type: "number",
    description: "How many devices can use this license, for all its seats together",
    condition: DEVICE_LIMIT_CONDITION,
  },
  {
    name: "error_code",
    type: "string",
    description:
      '"device_limit_reached" when the license is at its device limit, or "device_removed" when you removed this device in your Sales dashboard',
    condition: "only when a device is refused",
  },
];

export const SALE_DEVICE_FIELDS: FieldDefinition[] = [
  {
    name: "license_device_limit",
    type: "number",
    description: "How many devices can use the license, for all its seats together",
    condition: DEVICE_LIMIT_CONDITION,
  },
  {
    name: "license_device_count",
    type: "number",
    description: "How many devices use the license now",
    condition: DEVICE_LIMIT_CONDITION,
  },
  {
    name: "license_devices",
    type: "array",
    description: "Up to 100 devices, the most recently used first",
    condition: DEVICE_LIMIT_CONDITION,
    children: [
      { name: "id", type: "string", description: "Unique identifier of the device" },
      {
        name: "name",
        type: "string",
        description: "The device_name your app sent, or a short code when it sent none",
      },
      { name: "last_seen_at", type: "string", description: "When the device last verified the license, to the hour" },
      { name: "removed", type: "boolean", description: "Whether you removed the device in your Sales dashboard" },
    ],
  },
];

export const SUBSCRIBER_FIELDS: FieldDefinition[] = [
  { name: "id", type: "string", description: "Unique identifier for the subscriber" },
  { name: "email", type: "string", description: "Email address associated with the subscription" },
  { name: "product_id", type: "string", description: "Unique identifier of the product" },
  { name: "product_name", type: "string", description: "Name of the product" },
  { name: "user_id", type: "string", description: "Unique identifier of the subscriber's user account" },
  { name: "user_email", type: "string", description: "Email address of the subscriber's user account" },
  { name: "purchase_ids", type: "array", description: "Array of charge IDs belonging to this subscription" },
  { name: "created_at", type: "string", description: "ISO 8601 timestamp of when the subscription was created" },
  {
    name: "user_requested_cancellation_at",
    type: "string | null",
    description: "Timestamp when the user requested cancellation",
  },
  {
    name: "charge_occurrence_count",
    type: "number | null",
    description: "Number of charges made for this subscription",
  },
  { name: "quantity", type: "number", description: "Number of units, such as seats, that the subscription pays for" },
  {
    name: "recurrence",
    type: "string",
    description: 'Subscription duration (e.g. "monthly", "quarterly", "biannually", "yearly", "every_two_years")',
  },
  { name: "cancelled_at", type: "string | null", description: "Timestamp when the subscription was cancelled" },
  { name: "ended_at", type: "string | null", description: "Timestamp when the subscription ended" },
  { name: "failed_at", type: "string | null", description: "Timestamp of the last failed payment" },
  {
    name: "free_trial_ends_at",
    type: "string | null",
    description: "Timestamp when the free trial ends, if applicable",
  },
  { name: "license_key", type: "string", description: "License key for the subscription" },
  {
    name: "status",
    type: "string",
    description:
      'Subscription status: "alive", "payment_method_update_required", "pending_cancellation", "pending_failure", "failed_payment", "fixed_subscription_period_ended", or "cancelled"',
  },
];

export const SUBSCRIBER_SCHEDULED_CHANGE_FIELD: FieldDefinition = {
  name: "scheduled_change",
  type: "object | null",
  description:
    "A change the subscriber made that starts with the next charge, such as a cheaper tier or a lower quantity. Null when there is none or the subscription is cancelled",
  children: [
    {
      name: "effective_as_of",
      type: "string",
      description: "ISO 8601 timestamp at which the change will go into effect",
    },
    {
      name: "tier",
      type: "object | null",
      description: "Tier after the change",
      children: [
        { name: "id", type: "string", description: "Unique identifier of the tier" },
        { name: "name", type: "string", description: "Name of the tier" },
      ],
    },
    { name: "recurrence", type: "string", description: "Subscription duration after the change" },
    { name: "price_cents", type: "number", description: "Price of each charge after the change, in cents" },
    { name: "quantity", type: "number", description: "Number of units after the change" },
  ],
};

export const LICENSE_PURCHASE_FIELDS: FieldDefinition[] = [
  { name: "seller_id", type: "string", description: "Unique identifier of the seller" },
  { name: "product_id", type: "string", description: "Unique identifier of the product" },
  { name: "product_name", type: "string", description: "Name of the product" },
  { name: "permalink", type: "string", description: "Short permalink slug" },
  { name: "product_permalink", type: "string", description: "Full product URL" },
  { name: "email", type: "string", description: "Email address of the buyer" },
  {
    name: "price",
    type: "number",
    description:
      "Price paid in cents, without the tax Gumroad collects. To check that a buyer paid the listed price, compare price_including_listed_tax_cents, not price",
  },
  {
    name: "price_including_listed_tax_cents",
    type: "number",
    description:
      "Price plus any tax that was inside the listed price, in USD cents. Still counts that tax if a business gave a valid tax ID and was not charged it. Equal to price when tax was added on top",
  },
  { name: "tax_cents", type: "number", description: "Tax amount in cents" },
  {
    name: "tax_included_in_price",
    type: "boolean",
    description: "Whether tax was included in the sale price",
    condition: "omitted when the purchase was not taxable",
  },
  { name: "gumroad_fee", type: "number", description: "Gumroad fee in cents" },
  { name: "currency", type: "string", description: "ISO currency code" },
  { name: "quantity", type: "number", description: "Number of units purchased" },
  { name: "discover_fee_charged", type: "boolean", description: "Whether a Gumroad Discover fee was charged" },
  { name: "can_contact", type: "boolean", description: "Whether the seller can contact the buyer" },
  { name: "referrer", type: "string", description: 'Referrer URL or "direct"' },
  {
    name: "card",
    type: "object",
    description: "Payment card details",
    children: [
      { name: "visual", type: "string | null", description: "Masked card number" },
      { name: "type", type: "string | null", description: 'Card type (e.g. "visa")' },
    ],
  },
  { name: "order_number", type: "number", description: "Numeric order identifier" },
  { name: "sale_id", type: "string", description: "Unique identifier of the sale" },
  { name: "sale_timestamp", type: "string", description: "ISO 8601 timestamp of the sale" },
  { name: "purchaser_id", type: "string", description: "Unique identifier of the purchaser" },
  { name: "subscription_id", type: "string | null", description: "Subscription identifier if applicable" },
  { name: "variants", type: "string", description: "Formatted string of selected variants" },
  { name: "license_key", type: "string", description: "License key for the purchase" },
  { name: "is_multiseat_license", type: "boolean", description: "Whether this is a multi-seat license" },
  { name: "ip_country", type: "string", description: "Country name based on buyer's IP address" },
  { name: "recurrence", type: "string | null", description: "Subscription billing interval if applicable" },
  { name: "is_gift_receiver_purchase", type: "boolean", description: "Whether this purchase was received as a gift" },
  {
    name: "gift_price_including_listed_tax_cents",
    type: "number",
    description: "The gifter's price plus any tax that was inside the listed price, in cents",
    condition: "present on a gift recipient's purchase",
  },
  { name: "refunded", type: "boolean", description: "Whether the purchase has been refunded" },
  { name: "disputed", type: "boolean", description: "Whether a dispute has been filed" },
  { name: "dispute_won", type: "boolean", description: "Whether the dispute was won by the seller" },
  { name: "id", type: "string", description: "Unique identifier for the purchase" },
  { name: "created_at", type: "string", description: "ISO 8601 timestamp of when the purchase was created" },
  { name: "custom_fields", type: "array", description: "Custom fields from the purchase" },
  {
    name: "chargebacked",
    type: "boolean",
    description: "Whether the purchase was charged back",
    condition: "non-subscription product only",
  },
  {
    name: "subscription_ended_at",
    type: "string | null",
    description: "Timestamp when the subscription ended",
    condition: "subscription product only",
  },
  {
    name: "subscription_cancelled_at",
    type: "string | null",
    description: "Timestamp when the subscription was cancelled",
    condition: "subscription product only",
  },
  {
    name: "subscription_failed_at",
    type: "string | null",
    description: "Timestamp of the last failed charge",
    condition: "subscription product only",
  },
];

export const PAYOUT_FIELDS: FieldDefinition[] = [
  { name: "id", type: "string | null", description: "Unique identifier for the payout (null for upcoming payouts)" },
  { name: "amount", type: "string", description: "Payout amount as a decimal string" },
  { name: "currency", type: "string", description: 'ISO currency code (e.g. "USD")' },
  {
    name: "status",
    type: "string",
    description: 'Payout status: "payable", "completed", "pending", or "failed"',
  },
  { name: "created_at", type: "string", description: "ISO 8601 timestamp of when the payout was created" },
  { name: "processed_at", type: "string | null", description: "ISO 8601 timestamp of when the payout was processed" },
  {
    name: "payment_processor",
    type: "string",
    description: 'Payment processor used (e.g. "stripe", "paypal")',
  },
  {
    name: "bank_account_visual",
    type: "string | null",
    description: "Masked bank account number",
    condition: "present for Stripe payouts",
  },
  {
    name: "paypal_email",
    type: "string | null",
    description: "PayPal email address",
    condition: "present for PayPal payouts",
  },
];

export const PAYOUT_DETAIL_FIELDS: FieldDefinition[] = [
  { name: "id", type: "string | null", description: "Unique identifier for the payout (null for upcoming payouts)" },
  { name: "amount", type: "string", description: "Payout amount as a decimal string" },
  { name: "currency", type: "string", description: 'ISO currency code (e.g. "USD")' },
  {
    name: "status",
    type: "string",
    description: 'Payout status: "payable", "completed", "pending", or "failed"',
  },
  { name: "created_at", type: "string", description: "ISO 8601 timestamp of when the payout was created" },
  { name: "processed_at", type: "string | null", description: "ISO 8601 timestamp of when the payout was processed" },
  {
    name: "payment_processor",
    type: "string",
    description: 'Payment processor used (e.g. "stripe", "paypal")',
  },
  {
    name: "bank_account_visual",
    type: "string | null",
    description: "Masked bank account number",
    condition: "present for Stripe payouts",
  },
  {
    name: "paypal_email",
    type: "string | null",
    description: "PayPal email address",
    condition: "present for PayPal payouts",
  },
  {
    name: "sales",
    type: "array",
    description: "Array of sale IDs included in this payout",
    condition: 'omitted if include_sales is "false"',
  },
  {
    name: "refunded_sales",
    type: "array",
    description: "Array of refunded sale IDs in this payout",
    condition: 'omitted if include_sales is "false"',
  },
  {
    name: "disputed_sales",
    type: "array",
    description: "Array of disputed sale IDs in this payout",
    condition: 'omitted if include_sales is "false"',
  },
  {
    name: "transactions",
    type: "array",
    description: "Detailed transaction list matching payout CSV export",
    condition: 'present when include_transactions is "true"',
    children: [
      {
        name: "type",
        type: "string",
        description:
          'Transaction type (e.g. "Sale", "Chargeback", "Full Refund", "Partial Refund", "Affiliate Credit", "Payout Fee", etc.)',
      },
      { name: "date", type: "string", description: "Transaction date (YYYY-MM-DD)" },
      { name: "purchase_id", type: "string", description: "Associated purchase ID" },
      { name: "item_name", type: "string", description: "Name of the purchased item" },
      { name: "buyer_name", type: "string", description: "Name of the buyer" },
      { name: "buyer_email", type: "string", description: "Email of the buyer" },
      { name: "taxes", type: "number | string", description: "Tax amount" },
      { name: "shipping", type: "number | string", description: "Shipping amount" },
      { name: "sale_price", type: "number", description: "Sale price (negative for refunds/chargebacks)" },
      { name: "gumroad_fees", type: "number | string", description: "Gumroad fees" },
      { name: "net_total", type: "number", description: "Net total after fees (negative for refunds/chargebacks)" },
    ],
  },
];

export const USER_FIELDS: FieldDefinition[] = [
  { name: "bio", type: "string | null", description: "User's bio" },
  { name: "name", type: "string", description: "User's display name" },
  { name: "twitter_handle", type: "string | null", description: "User's Twitter handle" },
  { name: "id", type: "string", description: "Unique identifier for the user" },
  { name: "user_id", type: "string", description: "Alternate user ID, not currently used" },
  {
    name: "email",
    type: "string",
    description: "User's email address",
    condition: "available with the 'view_sales' scope",
  },
  { name: "url", type: "string", description: "User's Gumroad profile URL" },
  { name: "profile_picture_url", type: "string", description: "URL of the user's profile picture" },
  {
    name: "share_image_url",
    type: "string | null",
    description:
      "URL of the seller's storefront share image, shown in link previews of their storefront and its pages. Null when unset, in which case previews use the generated subscribe card or the profile picture. Available with the 'view_profile', 'edit_profile' or 'account' scope.",
  },
];

const INSTALLMENT_FILTER_FIELDS: FieldDefinition[] = [
  { name: "bought_products", type: "array", description: "Product IDs; recipients bought at least one" },
  { name: "not_bought_products", type: "array", description: "Product IDs; recipients bought none of them" },
  { name: "bought_variants", type: "array", description: "Variant IDs; recipients bought at least one" },
  { name: "not_bought_variants", type: "array", description: "Variant IDs; recipients bought none of them" },
  { name: "waitlisted_products", type: "array", description: "Product IDs; recipients joined at least one waitlist" },
  { name: "paid_more_than_cents", type: "number", description: "Minimum purchase price in US dollar cents" },
  { name: "paid_less_than_cents", type: "number", description: "Maximum purchase price in US dollar cents" },
  { name: "created_after", type: "string", description: "Earliest purchase or signup date (YYYY-MM-DD)" },
  { name: "created_before", type: "string", description: "Latest purchase or signup date (YYYY-MM-DD)" },
  {
    name: "not_purchased_since",
    type: "string",
    description: "Date (YYYY-MM-DD); recipients bought nothing on or after it",
  },
  { name: "bought_from", type: "string", description: "Purchase country" },
  { name: "active_customers_only", type: "boolean", description: "Whether canceled subscribers are excluded" },
  { name: "minimum_license_uses", type: "number", description: "Minimum number of license uses" },
  { name: "opened_post_id", type: "string", description: "ID of an email that recipients opened" },
  { name: "not_clicked_post_id", type: "string", description: "ID of an email that recipients did not click" },
];

export const INSTALLMENT_FIELDS: FieldDefinition[] = [
  { name: "id", type: "string", description: "Unique identifier for the email" },
  { name: "subject", type: "string | null", description: "Subject line" },
  { name: "message", type: "string | null", description: "HTML body" },
  {
    name: "audience_type",
    type: "string",
    description: 'Audience type, one of "audience", "seller", "follower", or "product"',
  },
  {
    name: "product_id",
    type: "string | null",
    description: "Product ID for product-targeted emails, null otherwise",
  },
  { name: "state", type: "string", description: 'Current state, one of "draft", "scheduled", or "published"' },
  { name: "published_at", type: "string | null", description: "Timestamp when the email was published" },
  { name: "scheduled_at", type: "string | null", description: "Timestamp when the email is scheduled to publish" },
  { name: "send_emails", type: "boolean", description: "Whether this post sends emails to its audience" },
  { name: "shown_on_profile", type: "boolean", description: "Whether this post is shown on the seller profile" },
  {
    name: "filters",
    type: "object",
    description: "Active audience filters; omitted filters do not restrict the audience",
    children: INSTALLMENT_FILTER_FIELDS,
  },
  {
    name: "audience_count",
    type: "number | null",
    description:
      "Estimated audience size. Pass include_audience_count=true to get it. Null if you do not ask for it or no estimate is available",
  },
  {
    name: "recipients_count",
    type: "number | null",
    description: "Delivered recipient count when available, null before publishing",
  },
  { name: "url", type: "string | null", description: "Public post URL when published, null otherwise" },
  { name: "created_at", type: "string", description: "ISO 8601 timestamp of when the email was created" },
  { name: "updated_at", type: "string", description: "ISO 8601 timestamp of when the email was last updated" },
];

const WORKFLOW_FILTER_FIELDS: FieldDefinition[] = [
  { name: "bought_products", type: "array", description: "Product permalinks that recipients must have bought" },
  {
    name: "not_bought_products",
    type: "array",
    description: "Product permalinks that recipients must not have bought",
  },
  { name: "bought_variants", type: "array", description: "Variant IDs that recipients must have bought" },
  {
    name: "not_bought_variants",
    type: "array",
    description: "Variant IDs that recipients must not have bought",
  },
  { name: "paid_more_than", type: "string", description: "Minimum purchase amount in the seller's currency" },
  { name: "paid_less_than", type: "string", description: "Maximum purchase amount in the seller's currency" },
  { name: "created_after", type: "string", description: "Earliest purchase or signup date" },
  { name: "created_before", type: "string", description: "Latest purchase or signup date" },
  { name: "bought_from", type: "string", description: "Purchase country" },
  {
    name: "active_customers_only",
    type: "boolean",
    description: "Whether recipients with canceled subscriptions are excluded",
  },
  { name: "minimum_license_uses", type: "number", description: "Minimum number of license uses" },
  {
    name: "affiliate_products",
    type: "array",
    description: "Product permalinks that recipients must promote as affiliates",
  },
];

export const WORKFLOW_EMAIL_FIELDS: FieldDefinition[] = [
  { name: "id", type: "string", description: "Unique identifier for the workflow email" },
  { name: "subject", type: "string | null", description: "Subject line" },
  { name: "message", type: "string | null", description: "HTML body" },
  {
    name: "audience_type",
    type: "string",
    description:
      'Audience type, one of "audience", "seller", "follower", "product", "variant", "affiliate", or "abandoned_cart"',
  },
  { name: "product_id", type: "string | null", description: "Target product ID, if any" },
  { name: "state", type: "string", description: 'Current state, one of "draft", "scheduled", or "published"' },
  { name: "published_at", type: "string | null", description: "Timestamp when the email was published" },
  { name: "send_emails", type: "boolean", description: "Whether this step sends an email" },
  {
    name: "delay",
    type: "object",
    description: "Delay after the workflow trigger",
    children: [
      { name: "amount", type: "number", description: "Delay amount" },
      { name: "unit", type: "string", description: 'Delay unit, one of "hour", "day", "week", or "month"' },
    ],
  },
  { name: "sent_count", type: "number", description: "Number of emails sent for this step" },
  { name: "open_count", type: "number", description: "Number of unique opens for this step" },
  {
    name: "open_rate",
    type: "number | null",
    description: "Unique opens as a percentage of sent emails; null before any emails are sent",
  },
  { name: "click_count", type: "number", description: "Number of unique clicks for this step" },
  {
    name: "click_rate",
    type: "number | null",
    description: "Unique clicks as a percentage of sent emails; null before any emails are sent",
  },
  { name: "created_at", type: "string", description: "ISO 8601 timestamp of when the email was created" },
  { name: "updated_at", type: "string", description: "ISO 8601 timestamp of when the email was last updated" },
];

export const WORKFLOW_EMAIL_WRITE_FIELDS: FieldDefinition[] = WORKFLOW_EMAIL_FIELDS.map((field) => {
  switch (field.name) {
    case "open_count":
      return {
        ...field,
        type: "number | null",
        description: "Number of unique opens for this step; null because write responses do not compute analytics",
      };
    case "open_rate":
      return {
        ...field,
        description: "Unique open rate; null because write responses do not compute analytics",
      };
    case "click_count":
      return {
        ...field,
        type: "number | null",
        description: "Number of unique clicks for this step; null because write responses do not compute analytics",
      };
    case "click_rate":
      return {
        ...field,
        description: "Unique click rate; null because write responses do not compute analytics",
      };
    default:
      return field;
  }
});

export const WORKFLOW_FIELDS: FieldDefinition[] = [
  { name: "id", type: "string", description: "Unique identifier for the workflow" },
  { name: "name", type: "string", description: "Workflow name" },
  {
    name: "audience_type",
    type: "string",
    description:
      'Audience type, one of "audience", "seller", "follower", "product", "variant", "affiliate", or "abandoned_cart"',
  },
  {
    name: "trigger",
    type: "string | null",
    description: 'Trigger override, "member_cancellation" or null for the default audience trigger',
  },
  { name: "product_id", type: "string | null", description: "Target product ID, if any" },
  { name: "variant_id", type: "string | null", description: "Target variant ID, if any" },
  { name: "state", type: "string", description: 'Current state, either "draft" or "published"' },
  { name: "published_at", type: "string | null", description: "Timestamp when the workflow was published" },
  {
    name: "first_published_at",
    type: "string | null",
    description: "Timestamp when the workflow was first published",
  },
  {
    name: "send_to_past_customers",
    type: "boolean",
    description: "Whether new steps also send to prior eligible recipients",
  },
  { name: "emails_count", type: "number", description: "Number of active email steps" },
  {
    name: "filters",
    type: "object",
    description: "Active audience filters; omitted filters do not restrict the audience",
    children: WORKFLOW_FILTER_FIELDS,
  },
  { name: "created_at", type: "string", description: "ISO 8601 timestamp of when the workflow was created" },
  { name: "updated_at", type: "string", description: "ISO 8601 timestamp of when the workflow was last updated" },
];

export const WORKFLOW_DETAIL_FIELDS: FieldDefinition[] = [
  ...WORKFLOW_FIELDS,
  {
    name: "emails",
    type: "array",
    description: "Active email steps ordered by delay",
    children: WORKFLOW_EMAIL_FIELDS,
  },
];

export const OFFER_CODE_FIELDS: FieldDefinition[] = [
  { name: "id", type: "string", description: "Unique identifier for the offer code" },
  { name: "name", type: "string", description: "Coupon code used at checkout" },
  {
    name: "amount_cents",
    type: "number",
    description: "Fixed discount amount in cents",
    condition: "present for fixed-amount offer codes",
  },
  {
    name: "percent_off",
    type: "number",
    description: "Percentage discount",
    condition: "present for percentage offer codes",
  },
  { name: "max_purchase_count", type: "number | null", description: "Maximum number of times this code can be used" },
  {
    name: "minimum_amount_cents",
    type: "number | null",
    description: "Minimum order total in cents required for the offer code to apply. null when there is no minimum.",
  },
  { name: "universal", type: "boolean", description: "Whether this code applies to all products" },
  {
    name: "currency_type",
    type: "string | null",
    description: "Currency for a fixed discount. Percentage discounts have no currency restriction.",
  },
  {
    name: "auto_apply",
    type: "boolean",
    description: "Whether this universal code applies automatically during its validity period",
  },
  {
    name: "sale_label",
    type: "string | null",
    description: 'Label for the automatic sale. The storefront displays "Sale" when this field is null.',
  },
  {
    name: "valid_at",
    type: "string | null",
    description: "Start time as an RFC 3339 timestamp in UTC. null means no start limit.",
  },
  {
    name: "expires_at",
    type: "string | null",
    description: "End time as an RFC 3339 timestamp in UTC. null means no end limit.",
  },
  { name: "times_used", type: "number", description: "Number of times this code has been redeemed" },
];

export const CUSTOM_FIELD_FIELDS: FieldDefinition[] = [
  { name: "id", type: "string", description: "Unique identifier for the custom field" },
  { name: "type", type: "string", description: 'Field type (e.g. "text", "terms")' },
  { name: "name", type: "string", description: "Name of the custom field" },
  { name: "required", type: "boolean", description: "Whether this field is required" },
  { name: "global", type: "boolean", description: "Whether this field applies globally" },
  { name: "collect_per_product", type: "boolean", description: "Whether this field is collected per product" },
  { name: "products", type: "array", description: "Array of product IDs this field is associated with" },
];

export const VARIANT_CATEGORY_FIELDS: FieldDefinition[] = [
  { name: "id", type: "string", description: "Unique identifier for the variant category" },
  { name: "title", type: "string", description: "Title of the variant category" },
];

export const VARIANT_FIELDS: FieldDefinition[] = [
  { name: "id", type: "string", description: "Unique identifier for the variant" },
  { name: "name", type: "string", description: "Name of the variant" },
  { name: "description", type: "string | null", description: "Description of the variant" },
  { name: "price_difference_cents", type: "number", description: "Price difference from the base price in cents" },
  {
    name: "max_purchase_count",
    type: "number | null",
    description: "Maximum number of purchases allowed for this variant",
  },
];

export const RESOURCE_SUBSCRIPTION_FIELDS: FieldDefinition[] = [
  { name: "id", type: "string", description: "Unique identifier for the resource subscription" },
  {
    name: "resource_name",
    type: "string",
    description: 'Subscribed resource name (e.g. "sale", "refund", "dispute")',
  },
  { name: "post_url", type: "string", description: "URL where webhook notifications are sent" },
];
