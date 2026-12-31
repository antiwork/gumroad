import { cast } from "../utils/cast";
import { hasType, isNumber, isRecord, isString } from "../utils/guards";

export type HeightMessage = { type: "height"; height: number };

export const isHeightMessage = (data: unknown): data is HeightMessage =>
  hasType(data, "height") && isNumber(data.height);

export type ScrollIntoViewMessage = { type: "scroll-into-view"; top: number; bottom: number };

export const isScrollIntoViewMessage = (data: unknown): data is ScrollIntoViewMessage =>
  hasType(data, "scroll-into-view") && isNumber(data.top) && isNumber(data.bottom);

const SCROLL_MARGIN = 16;

// The frame is as tall as its content, so a position inside it is an offset from the top of the frame.
export const scrollFramePartIntoView = (
  scroller: Element | Window,
  iframe: HTMLIFrameElement,
  { top, bottom }: ScrollIntoViewMessage,
) => {
  const frameTop = iframe.getBoundingClientRect().top;
  const above = frameTop + top - SCROLL_MARGIN;
  const below = frameTop + bottom + SCROLL_MARGIN - window.innerHeight;
  if (frameTop + top < 0) scroller.scrollBy({ top: above, behavior: "smooth" });
  else if (frameTop + bottom > window.innerHeight)
    scroller.scrollBy({ top: Math.min(above, below), behavior: "smooth" });
};

type TranslationsMessage = { type: "translations"; translations: Record<string, string> };

export const isTranslationsMessage = (data: unknown): data is TranslationsMessage =>
  hasType(data, "translations") && isRecord(data.translations) && Object.values(data.translations).every(isString);

const affiliateIdOfPage = () => {
  const searchParams = new URLSearchParams(window.location.search);
  return searchParams.get("affiliate_id") ?? searchParams.get("a");
};

const AFFILIATE_KEY = "gumroad-affiliate";

// A customer can arrive on one page with an affiliate's link and buy on another. Our cookie does not reach a
// checkout on the seller's website, so the website keeps the last affiliate. Our server decides how long it counts.
export const rememberAffiliate = () => {
  const id = affiliateIdOfPage();
  // Other tools use `a` too.
  if (!id || !/^\d+$/u.test(id)) return;
  try {
    localStorage.setItem(AFFILIATE_KEY, JSON.stringify({ id, clickedAt: Math.floor(Date.now() / 1000) }));
  } catch {}
};

export const addRememberedAffiliate = (url: URL) => {
  if (url.searchParams.has("affiliate_id")) return;
  try {
    const affiliate: unknown = JSON.parse(localStorage.getItem(AFFILIATE_KEY) ?? "null");
    if (!isRecord(affiliate) || !isString(affiliate.id) || !isNumber(affiliate.clickedAt)) return;
    url.searchParams.set("affiliate_id", affiliate.id);
    url.searchParams.set("affiliate_clicked_at", String(affiliate.clickedAt));
  } catch {}
};

export const parseProductURL = (href: string, customDomain?: string) => {
  try {
    const url = new URL(href);
    if (!isValidHost(url, customDomain)) return;

    // include affiliate params from the page containing the widget
    const affiliateId = affiliateIdOfPage();
    if (affiliateId) url.searchParams.set("affiliate_id", affiliateId);

    url.searchParams.set("referrer", window.location.href);

    if (isShortDomain(url.host)) return url;

    const matches = /\/a\/(?<affiliateId>.+)\/(?<permalink>.+)/u.exec(url.pathname);
    if (matches?.groups?.permalink && matches.groups.affiliateId) {
      url.pathname = `/l/${matches.groups.permalink}`;
      url.searchParams.set("affiliate_id", matches.groups.affiliateId);
    }

    if (!url.pathname.startsWith("/l/")) return null;

    return url;
  } catch {
    return null;
  }
};

// Match a host against a domain: the domain itself, or a subdomain of it.
//
// `endsWith` is wrong for this and was the bug: it treats the domain as a bare string suffix, so
// `notgumroad.com` and `evil-gumroad.com` both "end with" gumroad.com and passed. Anyone could
// register one and satisfy the check. Requiring the "." makes the boundary a label boundary
// instead of a character offset, which is the actual question being asked.
//
// An empty domain has to be rejected outright rather than left to the comparison: `.endsWith(".")`
// is true for any host written in fully-qualified trailing-dot form (`evil.example.`), which
// browsers treat as a real origin, so an empty domain would accept exactly what this rejects.
//
// `gumroad.com.` is the same DNS name as `gumroad.com`, but `URL` keeps the root dot in `url.host`
// and the browser treats it as a separate origin, so both sides are compared with one terminal dot
// removed. Only one is removed, which is why the empty-domain rejection above still has to stand.
const withoutRootDot = (value: string) => value.replace(/\.$/u, "");

// Same trailing-dot normalization for the short domain, which is matched exactly (no subdomains).
const isShortDomain = (host: string) => {
  const shortDomain = withoutRootDot(process.env.SHORT_DOMAIN);
  return shortDomain !== "" && withoutRootDot(host) === shortDomain;
};

const isHostOrSubdomainOf = (host: string, domain: string) => {
  const normalizedHost = withoutRootDot(host);
  const normalizedDomain = withoutRootDot(domain);
  return (
    normalizedDomain !== "" && (normalizedHost === normalizedDomain || normalizedHost.endsWith(`.${normalizedDomain}`))
  );
};

// Whether a URL is one of ours (or the seller's own storefront), used to decide which iframes the
// widget will talk to and which product URLs it will load.
//
// This is the widget's whole trust boundary — every `postMessage` handler gates on it — so it has
// to reject a host an attacker can register. Keep it a label-boundary comparison; see above.
//
// customDomain can legitimately be "": it is `new URL(script.src).host` (embed.ts, overlay.ts),
// which is empty for a host-less scheme such as a page saved to `file:`. The helper rejects it.
export const isValidHost = (url: URL, customDomain?: string) =>
  isHostOrSubdomainOf(url.host, cast<string>(process.env.ROOT_DOMAIN)) ||
  isShortDomain(url.host) ||
  (customDomain !== undefined && isHostOrSubdomainOf(url.host, customDomain));

export const onLoad = (cb: () => void) => {
  if (document.readyState === "complete") return cb();
  window.addEventListener("load", cb);
};
