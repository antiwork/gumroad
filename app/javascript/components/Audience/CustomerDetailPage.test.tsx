// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { Customer, LicenseDevice } from "$app/data/customers";

import CustomerDetailPage from "$app/components/Audience/CustomerDetailPage";
import { CurrentSellerProvider } from "$app/components/CurrentSeller";
import { UserAgentProvider } from "$app/components/UserAgent";

const mocks = vi.hoisted(() => ({ updateLicense: vi.fn(), removeLicenseDevice: vi.fn() }));
vi.mock("$app/data/customers", async (importOriginal) => ({
  ...(await importOriginal<typeof import("$app/data/customers")>()),
  ...mocks,
}));
vi.mock("@inertiajs/react", () => ({ Deferred: () => null, Link: () => null, router: {} }));
vi.stubGlobal("Routes", new Proxy({}, { get: () => () => "#" }));

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  vi.clearAllMocks();
});

const device = (id: string, removed = false): LicenseDevice => ({
  id,
  name: `Device ${id}`,
  last_seen_at: "2027-01-02T10:00:00Z",
  removed,
});

const customer: Customer = {
  id: "sale",
  email: "buyer@example.com",
  giftee_email: null,
  is_gift_sender_purchase: false,
  is_gift_receiver_purchase: false,
  is_existing_user: false,
  can_contact: true,
  name: "Buyer",
  is_bundle_purchase: false,
  can_edit_option: false,
  product: { name: "App", permalink: "app", native_type: "digital" },
  physical: null,
  shipping: null,
  created_at: "2027-01-01T10:00:00Z",
  price: {
    cents: 1000,
    cents_before_offer_code: 1000,
    cents_refundable: 1000,
    currency_type: "usd",
    recurrence: null,
    is_single_charge: false,
    tip_cents: null,
  },
  quantity: 1,
  discount: null,
  subscription: null,
  is_multiseat_license: false,
  upsell: null,
  referrer: null,
  is_additional_contribution: false,
  ppp: null,
  is_preorder: false,
  affiliate: null,
  call: null,
  commission: null,
  license: {
    id: "license",
    key: "SAMPLE-KEY",
    enabled: true,
    uses: 2,
    devices: { limit: 3, count: 2, next_page: null, items: [device("A"), device("B")] },
  },
  review: null,
  custom_fields: [],
  transaction_url_for_seller: null,
  is_access_revoked: null,
  refunded: false,
  partially_refunded: false,
  chargedback: false,
  dispute_lost: false,
  paypal_refund_expired: false,
  has_options: false,
  option: null,
  utm_link: null,
};

const renderPage = () =>
  render(
    <UserAgentProvider value={{ isMobile: false, locale: "en-US" }}>
      <CurrentSellerProvider value={null}>
        <CustomerDetailPage
          customer={customer}
          countries={[]}
          can_ping={false}
          can_email={false}
          show_refund_fee_notice={false}
          emails={[]}
          charges={[]}
          product_purchases={[]}
          purchase_history={{ count: 1, purchases: [] }}
        />
      </CurrentSellerProvider>
    </UserAgentProvider>,
  );

const click = async (name: string) => {
  fireEvent.click(screen.getByRole("button", { name }));
  await act(() => Promise.resolve());
};

describe("devices of a license key", () => {
  it("keeps a removed device removed when the page changes its number of columns", async () => {
    const width = vi.spyOn(window, "innerWidth", "get").mockReturnValue(1280);
    mocks.removeLicenseDevice.mockResolvedValue({ count: 1, device: device("B", true) });
    renderPage();
    await click("Remove: Device B");
    screen.getByRole("button", { name: "Allow again: Device B" });

    width.mockReturnValue(390);
    fireEvent(window, new Event("resize"));

    screen.getByRole("button", { name: "Allow again: Device B" });
    expect(document.body.textContent).toContain("Devices1 of 3");
  });

  it("keeps a removed device removed when an earlier change to the key ends later", async () => {
    let endDisabling = () => {};
    mocks.updateLicense.mockReturnValue(new Promise<void>((resolve) => (endDisabling = resolve)));
    mocks.removeLicenseDevice.mockResolvedValue({ count: 1, device: device("B", true) });
    renderPage();
    await click("Disable");
    await click("Remove: Device B");

    endDisabling();
    await act(() => Promise.resolve());

    screen.getByRole("button", { name: "Enable" });
    screen.getByRole("button", { name: "Allow again: Device B" });
  });
});
