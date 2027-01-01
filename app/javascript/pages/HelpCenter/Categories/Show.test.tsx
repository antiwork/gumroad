// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { categorySticker } from "$app/components/HelpCenterPage/illustrations";

import HelpCenterCategory from "./Show";

const mocks = vi.hoisted(() => ({ usePage: vi.fn() }));

vi.mock("@inertiajs/react", () => ({
  usePage: mocks.usePage,
  Link: ({ children, href }: { children: React.ReactNode; href: string }) => <a href={href}>{children}</a>,
}));
vi.mock("../Layout", () => ({
  HelpCenterLayout: ({ children }: { children: React.ReactNode }) => <div>{children}</div>,
}));
vi.mock("$app/components/HelpCenterPage/CategorySidebar", () => ({
  CategorySidebar: () => <nav />,
}));

const renderCategory = (slug: string) => {
  mocks.usePage.mockReturnValue({
    props: {
      category: { title: "Get paid", slug, articles: [] },
      sidebar_categories: [],
    },
  });
  return render(<HelpCenterCategory />);
};

afterEach(cleanup);

describe("HelpCenterCategory", () => {
  it("shows the category's sticker next to its title, hidden from screen readers", () => {
    renderCategory("320-get-paid");

    const sticker = screen.getByRole("heading", { name: "Get paid" }).parentElement?.querySelector("img");
    expect(sticker?.getAttribute("src")).toBe(categorySticker("320-get-paid"));
    expect(sticker?.getAttribute("alt")).toBe("");
  });

  it("shows the title alone for a category without a sticker", () => {
    const { container } = renderCategory("999-not-a-category");

    expect(screen.getByRole("heading", { name: "Get paid" })).toBeDefined();
    expect(container.querySelector("img")).toBeNull();
  });
});
