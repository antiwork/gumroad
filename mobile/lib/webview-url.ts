import { env } from "@/lib/env";
import { Platform } from "react-native";

const gumroadOrigin = new URL(env.EXPO_PUBLIC_GUMROAD_URL).origin;

const nativeSettingsScreens: Record<string, string> = {
  "/settings/payments": "/settings/payments",
};

/** The path of a gumroad.com URL without its last slash, or null for any other URL. */
export const gumroadPathname = (url: string) => {
  try {
    const { origin, pathname } = new URL(url);
    return origin === gumroadOrigin ? pathname.replace(/\/+$/, "") || "/" : null;
  } catch {
    return null;
  }
};

export const nativeScreenForWebViewUrl = (url: string) => {
  const normalized = gumroadPathname(url);
  return normalized === null ? null : (nativeSettingsScreens[normalized] ?? null);
};

// Pages that sell, with the page of a membership, where a buyer can move to a dearer plan. The app stores do not let an
// app sell digital products in a web view, so these open in the browser.
const storefrontPath =
  /^\/($|(l|discover|pricing|subscribe|subscriptions|coffee|features|blog|help)(\/|$)|checkout(\/returns)?$)/;

export const isStorefrontUrl = (url: string) => storefrontPath.test(gumroadPathname(url) ?? "");

export const SOCIAL_ACCOUNTS_PATH = "/settings/social_connections";

/**
 * Pages that open in the browser: the pages that sell, and the social accounts. Google does not allow its sign-in in a
 * web view, and a sign-in that starts in the web view cannot finish in the browser.
 */
export const isBrowserPageUrl = (url: string) => isStorefrontUrl(url) || gumroadPathname(url) === SOCIAL_ACCOUNTS_PATH;

const signedInPath =
  /^\/(dashboard|settings|products|bundles|emails|posts|workflows|followers|affiliates|collaborators|communities|customers|library|pages|payouts|wishlists|reviews|purchases|oauth\/applications|checkout\/(discounts|upsells|form|flash_sale))(\/|$)/;

/** Pages that only work with a session, which the browser of the phone may not have. */
export const isSignedInPageUrl = (url: string) => signedInPath.test(gumroadPathname(url) ?? "");

/** The token of a bought product's content page, which the app shows on its own screen. */
export const purchaseTokenFromUrl = (url: string) => gumroadPathname(url)?.match(/^\/d\/([^/]+)$/)?.[1] ?? null;

/** What the purchase screen needs to open a product from the page of its bundle. */
export const bundledPurchaseFromUrl = (url: string) => {
  const token = purchaseTokenFromUrl(url);
  const urlRedirectExternalId = token && new URL(url).searchParams.get("url_redirect_external_id");
  return token && urlRedirectExternalId ? { token, urlRedirectExternalId } : null;
};

export const isWebBuildPlayerUrl = (url: string, token: string) => gumroadPathname(url) === `/d/${token}/play`;

export const isWebBuildContentPageUrl = (url: string, token: string) => gumroadPathname(url) === `/d/${token}`;

export const webReaderUrl = (token: string, productFileId: string) =>
  new URL(
    `/read/${encodeURIComponent(token)}/${encodeURIComponent(productFileId)}`,
    env.EXPO_PUBLIC_GUMROAD_URL,
  ).toString();

export const buildAuthenticatedWebViewUrl = (
  path: string,
  accessToken: string,
  params: Record<string, string> = {},
) => {
  const url = new URL(path, env.EXPO_PUBLIC_GUMROAD_URL);
  for (const [key, value] of Object.entries(params)) url.searchParams.set(key, value);
  if (Platform.OS !== "web") {
    url.searchParams.set("access_token", accessToken);
    url.searchParams.set("mobile_token", env.EXPO_PUBLIC_MOBILE_TOKEN);
  }
  return url.toString();
};
