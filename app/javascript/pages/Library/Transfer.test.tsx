// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { DomainSettingsProvider } from "$app/components/DomainSettings";

import LibraryTransferPage from "./Transfer";

const mocks = vi.hoisted(() => ({ post: vi.fn(), processing: false, usePage: vi.fn() }));

vi.mock("@inertiajs/react", () => ({
  usePage: mocks.usePage,
  useForm: () => ({ post: mocks.post, processing: mocks.processing }),
  Link: ({ href, method, children }: { href: string; method?: string; children: React.ReactNode }) => (
    <a href={href} data-method={method}>
      {children}
    </a>
  ),
}));

beforeAll(() => {
  Object.assign(globalThis, {
    Routes: {
      library_path: () => "/library",
      logout_path: () => "/logout",
      settings_main_path: () => "/settings/main",
      accept_library_transfer_path: (token: string) => `/library/transfers/${token}/accept`,
    },
  });
});

afterEach(cleanup);
beforeEach(() => {
  mocks.post.mockReset();
  mocks.processing = false;
});

const readyTransfer = {
  token: "tok",
  sender_email: "sender@example.com",
  everything: false,
  product_names: ["Alpha"],
  product_count: 1,
  memberships: [{ name: "Club", price: "$10 a month", renews_on: "January 5, 2027" }],
  has_saved_card: true,
};

const renderPage = (status: string, transfer: typeof readyTransfer | null = null) => {
  mocks.usePage.mockReturnValue({ props: { status, transfer } });
  return render(
    <DomainSettingsProvider
      value={{
        scheme: "https",
        appDomain: "app.test",
        rootDomain: "test",
        shortDomain: "short.test",
        discoverDomain: "discover.test",
        thirdPartyAnalyticsDomain: "analytics.test",
        apiDomain: "api.test",
      }}
    >
      <LibraryTransferPage />
    </DomainSettingsProvider>,
  );
};

describe("LibraryTransferPage", () => {
  it("uses the layout that shows server flash messages", () => {
    expect(LibraryTransferPage.publicLayout).toBe(true);
  });

  it("names the sender and the product, and posts the accept", () => {
    renderPage("ready", { ...readyTransfer, memberships: [] });

    expect(screen.getByRole("heading", { level: 1, name: "Accept this transfer?" })).toBeTruthy();
    expect(
      screen.getByText(
        "sender@example.com wants to transfer a product to you. If you accept, it moves from their Library to yours.",
      ),
    ).toBeTruthy();
    expect(screen.getByText("Alpha")).toBeTruthy();
    expect(screen.queryByText(/you'll pay for/u)).toBeNull();
    expect(screen.queryByText(/card/u)).toBeNull();
    expect(screen.queryByText(/^and /u)).toBeNull();

    fireEvent.click(screen.getByRole("button", { name: "Accept transfer" }));
    expect(mocks.post).toHaveBeenCalledWith("/library/transfers/tok/accept");
  });

  it("disables accepting while the request runs", () => {
    mocks.processing = true;
    renderPage("ready", readyTransfer);

    expect(screen.getByRole("button", { name: "Accepting..." }).hasAttribute("disabled")).toBe(true);
  });

  it("counts the products it does not list", () => {
    renderPage("ready", { ...readyTransfer, everything: true, product_names: ["Alpha", "Beta"], product_count: 25 });

    expect(screen.getByRole("heading", { level: 1, name: "Accept this transfer?" })).toBeTruthy();
    expect(
      screen.getByText(
        "sender@example.com wants to transfer everything in their Library to you. If you accept, it moves to your Library.",
      ),
    ).toBeTruthy();
    expect(screen.getByRole("heading", { name: "25 products" })).toBeTruthy();
    expect(screen.getByText("and 23 more")).toBeTruthy();
  });

  it("says a membership renews on the recipient's saved card", () => {
    renderPage("ready", readyTransfer);

    expect(screen.getByText("You'll pay $10 a month, starting January 5, 2027.")).toBeTruthy();
    expect(screen.getByText("It renews on the card saved to your Gumroad account.")).toBeTruthy();
    expect(screen.queryByText(/don't have a saved card/u)).toBeNull();
  });

  it("says a membership ends unless the recipient without a card adds one", () => {
    renderPage("ready", { ...readyTransfer, has_saved_card: false });

    expect(screen.getByRole("status").textContent).toBe(
      "You don't have a saved card. Add one before that date, or the membership ends. After you accept, you can add it from Subscriptions in your Library.",
    );
    expect(screen.queryByText(/It renews/u)).toBeNull();
  });

  it.each([
    ["wrong_account", "This transfer was sent to another email address.", "Log out", "/logout"],
    ["own", "You sent this transfer.", "Go to Library", "/library"],
    ["unconfirmed", "Confirm your email first.", "Go to Settings", "/settings/main"],
    ["unavailable", "This transfer is no longer available.", "Go to Library", "/library"],
  ])("explains the %s status and offers the next step", (status, title, action, href) => {
    renderPage(status);

    expect(screen.getByText(title)).toBeTruthy();
    expect(screen.getByRole("link", { name: action }).getAttribute("href")).toBe(href);
    expect(screen.queryByRole("button", { name: "Accept transfer" })).toBeNull();
  });

  it("logs out with the method that returns to this link", () => {
    renderPage("wrong_account");

    expect(screen.getByRole("link", { name: "Log out" }).getAttribute("data-method")).toBe("delete");
  });
});
