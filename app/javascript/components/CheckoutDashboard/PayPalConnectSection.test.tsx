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

const paypalConnect = (block: AdultContentPayPalBlock | null, needsDisputePermission = false): PayPalConnect => ({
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
  needs_dispute_permission: needsDisputePermission,
});

const renderSection = (block: AdultContentPayPalBlock | null) =>
  render(
    <PayPalConnectSection paypalConnect={paypalConnect(block)} connectAccountFeeInfo={{ summary: "", items: [] }} />,
  );

describe("PayPalConnectSection adult content notice", () => {
  afterEach(cleanup);

  it("names the profile field and the keyword that hide PayPal", () => {
    renderSection({ field: "name", keyword: "boudoir" });

    const alert = screen.getByRole("alert");
    expect(alert.textContent).toContain("PayPal is hidden at checkout.");
    expect(alert.textContent).toContain('Your name contains "boudoir", which we treat as adult content.');
    expect(screen.getByRole("link", { name: "Edit your profile" }).getAttribute("href")).toBe("/settings_profile_path");
  });

  it("points a username match at the main settings", () => {
    renderSection({ field: "username", keyword: "nsfw" });

    expect(screen.getByRole("alert").textContent).toContain('Your username contains "nsfw"');
    expect(screen.getByRole("link", { name: "Change your username" }).getAttribute("href")).toBe("/settings_main_path");
  });

  it("says the whole store is rated adult when every product is marked adult", () => {
    renderSection({ field: "all_adult_products", keyword: null });

    expect(screen.getByRole("alert").textContent).toContain("Your store is marked as adult content.");
    expect(screen.getByRole("link", { name: "Contact support" }).getAttribute("href")).toBe("/help_center_root_path");
  });

  it("shows no notice when PayPal is not hidden", () => {
    renderSection(null);

    expect(screen.queryByRole("alert")).toBeNull();
  });
});

describe("PayPalConnectSection dispute permission notice", () => {
  afterEach(cleanup);

  it("offers a reconnect when the seller has not granted dispute updates", () => {
    render(
      <PayPalConnectSection
        paypalConnect={paypalConnect(null, true)}
        connectAccountFeeInfo={{ summary: "", items: [] }}
      />,
    );

    expect(screen.getByRole("status").textContent).toContain("Optional: add download records to PayPal disputes.");
    expect(screen.getByRole("link", { name: "Reconnect PayPal" }).getAttribute("href")).toBe("/connect_paypal_path");
  });

  it("shows no notice when the permission is granted", () => {
    renderSection(null);

    expect(screen.queryByRole("link", { name: "Reconnect PayPal" })).toBeNull();
  });
});
