import { describe, expect, it } from "vitest";

import { currentSubnavItem, isViewOfCurrentPage, type SubnavItem } from "$app/utils/dashboardNav";

const at = (path: string) => new URL(path, "https://gumroad.com");
const titleAt = (items: SubnavItem[], path: string) => currentSubnavItem(items, at(path))?.title ?? null;

const library: SubnavItem[] = [
  { title: "Purchases", href: "/library" },
  { title: "Subscriptions", href: "/library?subscriptions_only=true" },
  { title: "Saved", href: "/wishlists" },
  { title: "Following", href: "/wishlists/following" },
];
const profile: SubnavItem[] = [
  { title: "About", href: "/profile?tab=about" },
  { title: "Design", href: "/profile?tab=design" },
];

describe("currentSubnavItem", () => {
  it("names the row whose path is the page's", () => {
    expect(titleAt(library, "/wishlists")).toBe("Saved");
    expect(titleAt(library, "/wishlists/")).toBe("Saved");
    expect(titleAt(library, "/wishlists/following")).toBe("Following");
  });

  it("names no row on a page under a row's path", () => {
    expect(titleAt(library, "/wishlists/abc123")).toBeNull();
    expect(titleAt(library, "/products")).toBeNull();
  });

  it("tells rows that share a path apart by their query", () => {
    expect(titleAt(library, "/library")).toBe("Purchases");
    expect(titleAt(library, "/library?subscriptions_only=true")).toBe("Subscriptions");
    expect(titleAt(library, "/library?sort=recent")).toBe("Purchases");
    expect(titleAt(profile, "/profile?tab=design")).toBe("Design");
  });

  it("falls back to a path's first row when the page names none of their parameters", () => {
    expect(titleAt(profile, "/profile")).toBe("About");
    expect(titleAt(profile, "/profile?tab=unknown")).toBe("About");
  });

  it("skips rows that open elsewhere", () => {
    const settings: SubnavItem[] = [
      { title: "AI connectors", href: "/mcp", external: true },
      { title: "Billing", href: "https://app.gumroad.com/settings/billing" },
    ];
    expect(titleAt(settings, "/mcp")).toBeNull();
    expect(titleAt(settings, "/settings/billing")).toBeNull();
  });
});

describe("isViewOfCurrentPage", () => {
  it("is true only for another tab of the page being viewed", () => {
    expect(isViewOfCurrentPage("/profile?tab=design", at("/profile"))).toBe(true);
    expect(isViewOfCurrentPage("https://gumroad.com/profile?tab=share", at("/profile?tab=design"))).toBe(true);
    expect(isViewOfCurrentPage("/profile?tab=design", at("/products"))).toBe(false);
    expect(isViewOfCurrentPage("/library?subscriptions_only=true", at("/library"))).toBe(false);
    expect(isViewOfCurrentPage("https://seller.gumroad.com/profile?tab=design", at("/profile"))).toBe(false);
  });
});
