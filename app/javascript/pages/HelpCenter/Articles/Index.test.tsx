// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import HelpCenterIndex from "$app/pages/HelpCenter/Articles/Index";

import { categorySticker } from "$app/components/HelpCenterPage/illustrations";

vi.mock("@inertiajs/react", () => ({
  usePage: () => ({
    props: {
      categories: [
        {
          url: "/help/category/320-get-paid",
          slug: "320-get-paid",
          title: "Get paid",
          audience: "Sellers",
          articles: [{ url: "/help/article/1", title: "Getting paid" }],
        },
      ],
    },
  }),
}));
vi.mock("$app/components/NavigationButton", () => ({
  NavigationButtonInertia: ({ href, children }: { href: string; children: React.ReactNode }) => (
    <a href={href}>{children}</a>
  ),
}));
vi.mock("$app/components/Support/ContactSupportModal", () => ({ SUPPORT_EMAIL: "help@example.com" }));
vi.mock("$app/pages/HelpCenter/Layout", () => ({
  HelpCenterLayout: ({ children }: { children: React.ReactNode }) => <div>{children}</div>,
}));

afterEach(cleanup);

const search = (value: string) =>
  fireEvent.change(screen.getByPlaceholderText("Search articles..."), { target: { value } });

describe("help center search", () => {
  it("says so when no article matches, and offers support", () => {
    render(<HelpCenterIndex />);
    expect(screen.queryByRole("status")).toBeNull();

    search("zebra");
    expect(screen.getByRole("status").textContent).toContain("No articles match “zebra”");
    expect(screen.getByRole("link", { name: "email support" }).getAttribute("href")).toBe("mailto:help@example.com");

    search("paid");
    expect(screen.queryByRole("status")).toBeNull();
    expect(screen.getByRole("link", { name: "Getting paid" })).toBeDefined();
  });
});

describe("help center pictures", () => {
  it("shows the hero picture with its alt text", () => {
    render(<HelpCenterIndex />);

    expect(screen.getByRole("img", { name: /asks “How\?”/u })).toBeDefined();
  });

  it("puts the category's sticker next to its heading, hidden from screen readers", () => {
    const { container } = render(<HelpCenterIndex />);

    const heading = screen.getByRole("heading", { name: "Get paid" });
    const sticker = heading.parentElement?.querySelector("img");
    expect(sticker?.getAttribute("src")).toBe(categorySticker("320-get-paid"));
    expect(sticker?.getAttribute("alt")).toBe("");
    expect(container.querySelectorAll('img[alt=""]')).toHaveLength(1);
  });
});
