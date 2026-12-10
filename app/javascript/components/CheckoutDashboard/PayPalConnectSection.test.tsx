// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import PayPalConnectSection, {
  type AdultContentPayPalBlock,
  type PayPalConnect,
} from "$app/components/CheckoutDashboard/PayPalConnectSection";

vi.stubGlobal("Routes", new Proxy({}, { get: (_target, name) => () => `/${String(name)}` }));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));

const paypalConnect = (block: AdultContentPayPalBlock | null): PayPalConnect => ({
  email: null,
  charge_processor_merchant_id: "B66YJBBNCRW6L",
  charge_processor_verified: true,
  needs_email_confirmation: false,
  unsupported_countries: ["Brazil"],
  show_paypal_connect: true,
  allow_paypal_connect: true,
  paypal_disconnect_allowed: true,
  paypal_disconnect_removes_payout_rail: false,
  paypal_disconnect_blocks_publishing: false,
  payout_setup_method: "paypal_email",
  adult_content_paypal_block: block,
});

const renderSection = (block: AdultContentPayPalBlock | null) =>
  render(
    <PayPalConnectSection paypalConnect={paypalConnect(block)} connectAccountFeeInfo={{ summary: "", items: [] }} />,
  );

describe("PayPalConnectSection adult content notice", () => {
  afterEach(cleanup);

  it("names the profile field and the keyword that hide PayPal", () => {
    renderSection({ field: "bio", keyword: "lingerie" });

    const alert = screen.getByRole("alert");
    expect(alert.textContent).toContain("Customers can't pay with PayPal on any of your products.");
    expect(alert.textContent).toContain('Your profile bio contains the word "lingerie"');
    expect(screen.getByRole("link", { name: "profile settings" }).getAttribute("href")).toBe("/settings_profile_path");
  });

  it("points a username match at the main settings", () => {
    renderSection({ field: "username", keyword: "nsfw" });

    expect(screen.getByRole("alert").textContent).toContain('Your username contains the word "nsfw"');
    expect(screen.getByRole("link", { name: "settings" }).getAttribute("href")).toBe("/settings_main_path");
  });

  it("says the whole store is rated adult when every product is marked adult", () => {
    renderSection({ field: "all_adult_products", keyword: null });

    expect(screen.getByRole("alert").textContent).toContain("Gumroad has rated your whole store as adult content");
  });

  it("shows no notice when PayPal is not hidden", () => {
    renderSection(null);

    expect(screen.queryByRole("alert")).toBeNull();
  });
});
