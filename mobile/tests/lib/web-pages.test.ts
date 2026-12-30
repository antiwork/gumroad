import {
  ACCOUNT_PAGE_GROUPS,
  isPurchasePageId,
  isWebPageId,
  isWebPageShown,
  membershipUrl,
  PURCHASE_PAGES,
  socialAccountsUrl,
  WEB_PAGES,
  type WebPageId,
} from "@/lib/web-pages";
import { isBrowserPageUrl, isSignedInPageUrl } from "@/lib/webview-url";

const pageIds = Object.keys(WEB_PAGES) as WebPageId[];

describe("web pages", () => {
  it.each(pageIds)("keeps %s inside the app, signed in", (id) => {
    const url = `https://example.com${WEB_PAGES[id].path}`;
    expect(isSignedInPageUrl(url)).toBe(true);
    expect(isBrowserPageUrl(url)).toBe(false);
  });

  it("sends the social accounts to the browser, from a row and from a link in a page", () => {
    expect(socialAccountsUrl).toBe("https://example.com/settings/social_connections");
    expect(isBrowserPageUrl(socialAccountsUrl)).toBe(true);
  });

  it("lists each page once in the account screen", () => {
    const listed = ACCOUNT_PAGE_GROUPS.flatMap(({ pages }) => pages);
    expect(new Set(listed).size).toBe(listed.length);
  });

  it("only opens pages of the catalogue", () => {
    expect(isWebPageId("payouts")).toBe(true);
    expect(isWebPageId("https://evil.example")).toBe(false);
    expect(isWebPageId("toString")).toBe(false);
    expect(isPurchasePageId("receipt")).toBe(true);
    expect(isPurchasePageId("constructor")).toBe(false);
  });

  it("hides the pages for sellers only once the account is known to be a buyer", () => {
    expect(isWebPageShown("workflows", true)).toBe(true);
    expect(isWebPageShown("workflows", null)).toBe(true);
    expect(isWebPageShown("workflows", false)).toBe(false);
    expect(isWebPageShown("wishlists", false)).toBe(true);
  });

  it("escapes what goes into the address of a purchase page", () => {
    expect(PURCHASE_PAGES.receipt.path({ id: "a/b==", email: "mira+zines@example.com" })).toBe(
      "/purchases/a%2Fb%3D%3D/receipt?email=mira%2Bzines%40example.com",
    );
    expect(membershipUrl("a/b==")).toBe("https://example.com/subscriptions/a%2Fb%3D%3D/manage");
  });
});
