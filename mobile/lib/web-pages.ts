import type { LineIconName } from "@/components/icon";
import { env } from "@/lib/env";
import { SOCIAL_ACCOUNTS_PATH } from "@/lib/webview-url";

interface WebPage {
  title: string;
  icon: LineIconName;
  path: string;
  keywords?: string;
  /** The page has a form that the Save button in the header submits. */
  hasSave?: boolean;
  /** Only useful to someone who sells: hidden for accounts without products. */
  creatorOnly?: boolean;
}

const page = (definition: WebPage) => definition;

/** Pages of gumroad.com that the app shows signed in, because they have no native screen. */
export const WEB_PAGES = {
  payouts: page({
    title: "Payouts",
    icon: "wallet",
    path: "/payouts",
    keywords: "balance money bank withdraw taxes 1099",
  }),
  "custom-pages": page({
    title: "Custom pages",
    icon: "window",
    path: "/pages",
    keywords: "website site",
    creatorOnly: true,
  }),
  "archived-products": page({
    title: "Archived products",
    icon: "archive",
    path: "/products/archived",
    creatorOnly: true,
  }),
  "affiliated-products": page({
    title: "Affiliated products",
    icon: "link",
    path: "/products/affiliated",
    keywords: "affiliate commission promote",
  }),
  "collab-products": page({
    title: "Collab products",
    icon: "people-handshake",
    path: "/products/collabs",
    keywords: "collaborations",
  }),
  "piracy-reports": page({
    title: "Piracy reports",
    icon: "copyright",
    path: "/dashboard/piracy_reports",
    keywords: "copyright dmca takedown stolen",
    creatorOnly: true,
  }),
  emails: page({
    title: "Emails",
    icon: "envelope",
    path: "/emails",
    keywords: "posts newsletter broadcast send write",
    creatorOnly: true,
  }),
  workflows: page({
    title: "Workflows",
    icon: "workflow",
    path: "/workflows",
    keywords: "automation sequence drip abandoned cart",
    creatorOnly: true,
  }),
  subscribers: page({
    title: "Subscribers",
    icon: "bell",
    path: "/followers",
    keywords: "followers audience mailing list",
    creatorOnly: true,
  }),
  communities: page({ title: "Communities", icon: "community", path: "/communities", keywords: "chat members" }),
  affiliates: page({
    title: "Affiliates",
    icon: "share",
    path: "/affiliates",
    keywords: "commission referral partners",
    creatorOnly: true,
  }),
  collaborators: page({
    title: "Collaborators",
    icon: "group",
    path: "/collaborators",
    keywords: "invitations split revenue",
  }),
  discounts: page({
    title: "Discounts",
    icon: "discount",
    path: "/checkout/discounts",
    keywords: "coupon offer code sale flash",
    creatorOnly: true,
  }),
  upsells: page({
    title: "Upsells",
    icon: "trending-up",
    path: "/checkout/upsells",
    keywords: "cross-sell offer",
    creatorOnly: true,
  }),
  "checkout-form": page({
    title: "Checkout form",
    icon: "cart",
    path: "/checkout/form",
    keywords: "custom fields tipping recommendations",
    creatorOnly: true,
  }),
  "audience-analytics": page({
    title: "Audience growth",
    icon: "chart-line",
    path: "/dashboard/audience",
    keywords: "analytics followers",
    creatorOnly: true,
  }),
  churn: page({
    title: "Churn",
    icon: "chart-spline",
    path: "/dashboard/churn",
    keywords: "analytics memberships cancellations",
    creatorOnly: true,
  }),
  "utm-links": page({
    title: "UTM links",
    icon: "link-alt",
    path: "/dashboard/utm_links",
    keywords: "analytics campaign tracking",
    creatorOnly: true,
  }),
  wishlists: page({ title: "Wishlists", icon: "bookmark-heart", path: "/wishlists", keywords: "saved" }),
  "followed-wishlists": page({
    title: "Followed wishlists",
    icon: "bookmarks",
    path: "/wishlists/following",
    keywords: "saved",
  }),
  reviews: page({ title: "Reviews", icon: "star", path: "/reviews", keywords: "rating rate" }),
  "account-settings": page({
    title: "Account settings",
    icon: "user",
    path: "/settings",
    keywords: "email address notifications currency timezone support",
    hasSave: true,
  }),
  team: page({ title: "Team", icon: "group", path: "/settings/team", keywords: "members invite roles" }),
  password: page({
    title: "Password and security",
    icon: "lock",
    path: "/settings/password",
    keywords: "two-factor authentication authenticator passkey",
  }),
  billing: page({
    title: "Billing details",
    icon: "receipt",
    path: "/settings/billing",
    keywords: "invoice vat business",
    hasSave: true,
  }),
  "third-party-analytics": page({
    title: "Third-party analytics",
    icon: "bar-chart",
    path: "/settings/third_party_analytics",
    keywords: "google facebook pixel tracking",
    hasSave: true,
    creatorOnly: true,
  }),
  applications: page({
    title: "Apps with access",
    icon: "grid-search",
    path: "/settings/authorized_applications",
    keywords: "authorized oauth integrations",
  }),
  advanced: page({
    title: "Advanced",
    icon: "slider",
    path: "/settings/advanced",
    keywords: "custom domain api ping blocked emails delete account applications",
    hasSave: true,
  }),
} as const satisfies Record<string, WebPage>;

export type WebPageId = keyof typeof WEB_PAGES;

export const isWebPageId = (id: string): id is WebPageId => Object.hasOwn(WEB_PAGES, id);

export const webPage = (id: WebPageId): WebPage => WEB_PAGES[id];

export const isWebPageShown = (id: WebPageId, isCreator: boolean | null) =>
  !(isCreator === false && webPage(id).creatorOnly);

/** The pages behind the avatar, in groups. */
export const ACCOUNT_PAGE_GROUPS: { title: string; pages: WebPageId[] }[] = [
  {
    title: "Products",
    pages: ["archived-products", "affiliated-products", "collab-products", "custom-pages", "piracy-reports"],
  },
  { title: "Audience", pages: ["emails", "workflows", "subscribers", "communities", "affiliates", "collaborators"] },
  { title: "Checkout", pages: ["discounts", "upsells", "checkout-form"] },
  { title: "Insights", pages: ["audience-analytics", "churn", "utm-links"] },
  { title: "Purchases", pages: ["wishlists", "followed-wishlists", "reviews"] },
];

/** Pages about one purchase, which need its ID. */
export const PURCHASE_PAGES = {
  receipt: {
    title: "Receipt",
    path: ({ id, email }: PurchasePageParams) =>
      `/purchases/${encodeURIComponent(id)}/receipt?email=${encodeURIComponent(email)}`,
  },
  invoice: {
    title: "Invoice",
    path: ({ id, email }: PurchasePageParams) =>
      `/purchases/${encodeURIComponent(id)}/invoice/new?email=${encodeURIComponent(email)}`,
  },
};

interface PurchasePageParams {
  id: string;
  email: string;
}

export type PurchasePageId = keyof typeof PURCHASE_PAGES;

export const isPurchasePageId = (id: string): id is PurchasePageId => Object.hasOwn(PURCHASE_PAGES, id);

/** Opens in the browser and not in the app, because a buyer can pay for another plan there. */
export const membershipUrl = (id: string) =>
  new URL(`/subscriptions/${encodeURIComponent(id)}/manage`, env.EXPO_PUBLIC_GUMROAD_URL).toString();

/** Opens in the browser and not in the app, because the other sites do not let people sign in inside an app. */
export const socialAccountsUrl = new URL(SOCIAL_ACCOUNTS_PATH, env.EXPO_PUBLIC_GUMROAD_URL).toString();
