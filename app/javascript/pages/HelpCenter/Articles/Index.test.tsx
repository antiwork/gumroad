// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import HelpCenterIndex from "$app/pages/HelpCenter/Articles/Index";

vi.mock("@inertiajs/react", () => ({
  usePage: () => ({
    props: {
      categories: [
        {
          url: "/help/category/payouts",
          title: "Payouts",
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
