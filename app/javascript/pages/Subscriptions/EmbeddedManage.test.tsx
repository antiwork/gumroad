// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { type CardSetupRecaptcha } from "$app/data/card_setup_recaptcha";
import { getReusablePaymentMethodResult } from "$app/data/payment_method_result";
import EmbeddedManage from "$app/pages/Subscriptions/EmbeddedManage";
import { cast } from "$app/utils/cast";

import { LoggedInUserProvider } from "$app/components/LoggedInUser";
import { RecaptchaCancelledError } from "$app/components/useRecaptcha";

vi.stubGlobal("Routes", new Proxy({}, { get: () => () => "#" }));
vi.stubGlobal("SSR", false);

// Stands in for Inertia's page host: a reload and a cancellation keep the component and bring the server's new props.
const inertia = vi.hoisted(() => {
  const host = {
    props: {},
    serverProps: {},
    rerender: () => {},
    respond: (options: { onFinish?: () => void } = {}) => {
      host.props = host.serverProps;
      host.rerender();
      options.onFinish?.();
    },
    reload: vi.fn((options?: { onFinish?: () => void }) => host.respond(options)),
    post: vi.fn((_form: object) => host.respond()),
  };
  return host;
});
vi.mock("@inertiajs/react", () => ({
  usePage: () => ({ props: inertia.props }),
  useForm: (form: object) => ({ post: () => inertia.post(form) }),
  router: { reload: inertia.reload },
  Head: () => null,
}));

const mocks = vi.hoisted(() => ({
  updateSubscription: vi.fn(),
  showAlert: vi.fn(),
  executeRecaptcha: vi.fn(),
  tax: 0,
  newCard: { type: "new", cardParamsResult: { type: "cc", cardParams: { status: "success", reusable: true } } },
}));
vi.mock("$app/data/subscription", () => ({ updateSubscription: mocks.updateSubscription }));
vi.mock("$app/data/purchase", () => ({ confirmLineItem: vi.fn() }));
vi.mock("$app/data/customer_surcharge", () => ({
  getSurcharges: vi.fn(({ products }: { products: { price: number }[] }) =>
    Promise.resolve({
      vat_id_valid: false,
      has_vat_id_input: false,
      shipping_rate_cents: 0,
      tax_cents: products[0]?.price ? mocks.tax : 0,
      tax_included_cents: 0,
      subtotal: products[0]?.price ?? 0,
      buyer_currency_quote: null,
    }),
  ),
}));
vi.mock("$app/data/payment_method_result", () => ({
  getPaymentMethodResult: vi.fn((method: { type: string }) =>
    Promise.resolve(method.type === "saved" ? { type: "saved" } : mocks.newCard),
  ),
  getReusablePaymentMethodResult: vi.fn((method: { type: string }) =>
    Promise.resolve(method.type === "saved" ? { type: "saved" } : mocks.newCard),
  ),
  getPaymentRequestPaymentMethodResult: vi.fn(),
  getReusablePaymentRequestPaymentMethodResult: vi.fn(),
}));
vi.mock("@stripe/react-stripe-js", () => ({
  useStripe: () => null,
  Elements: ({ children }: { children: React.ReactNode }) => children,
  CardElement: ({ onReady }: { onReady: (element: object) => void }) => {
    React.useEffect(() => {
      onReady({});
    }, []);
    return <div>Card number, date and code</div>;
  },
}));
vi.mock("$app/utils/stripe_loader", () => ({ getCheckoutStripeInstance: vi.fn(), getStripeInstance: vi.fn() }));
vi.mock("$app/components/DesignSettings", () => ({ useFont: () => ({ name: "Inter", url: "inter.woff2" }) }));
vi.mock("$app/components/useRecaptcha", () => ({
  useRecaptcha: () => ({ execute: mocks.executeRecaptcha, container: null }),
  RecaptchaDisclosure: () => null,
  RECAPTCHA_UNAVAILABLE_MESSAGE: "unavailable",
  RECAPTCHA_CANCELLED_MESSAGE: "The security check was closed.",
  RecaptchaUnavailableError: class extends Error {},
  RecaptchaCancelledError: class extends Error {},
}));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: mocks.showAlert, dismissAlert: vi.fn() }));

const tier = (id: string, name: string, cents: number) => ({
  id,
  name,
  quantity_left: null,
  description: null,
  price_difference_cents: null,
  recurrence_price_values: {
    monthly: { price_cents: cents, suggested_price_cents: null },
    yearly: { price_cents: cents * 10, suggested_price_cents: null },
  },
  is_pwyw: false,
  duration_in_minutes: null,
});

// Three seats at $4, renewed on January 30, with $11.92 of the month not used yet.
const pageProps = ({
  product = {},
  subscription = {},
  ...overrides
}: {
  product?: Record<string, unknown>;
  subscription?: Record<string, unknown>;
  [key: string]: unknown;
} = {}) => ({
  product: {
    id: "product-id",
    permalink: "membership",
    name: "Harbor Tools",
    native_type: "membership",
    require_shipping: false,
    custom_fields: [],
    supports_paypal: "native",
    paypal_card_funding_disabled: false,
    link_disabled: false,
    creator: { id: "seller-id", name: "Seller", profile_url: "", avatar_url: "" },
    currency_code: "usd",
    options: [tier("seat", "Seat on our server", 400)],
    price_cents: 0,
    is_tiered_membership: true,
    is_legacy_subscription: false,
    is_multiseat_license: true,
    recurrences: [{ id: "price-monthly", recurrence: "monthly", price_cents: 400 }],
    pwyw: null,
    installment_plan: null,
    exchange_rate: 1,
    shippable_country_codes: [],
    ...product,
  },
  subscription: {
    id: "subscription-id",
    recurrence: "monthly",
    option_id: "seat",
    price: 1200,
    original_price: 1200,
    pre_discount_price: 1200,
    quantity: 3,
    alive: true,
    pending_cancellation: false,
    prorated_discount_price_cents: 1192,
    discount: null,
    option_discounts: {},
    end_time_of_subscription: "2099-01-30T12:00:00Z",
    successful_purchases_count: 2,
    remaining_charges_count: null,
    is_in_free_trial: false,
    is_test: false,
    is_overdue_for_charge: false,
    payment_method_update_required: false,
    payment_method_confirmation_pending: false,
    is_gift: false,
    is_installment_plan: false,
    current_recurrence_available: true,
    ...subscription,
  },
  contact_info: {
    email: "hal@example.com",
    full_name: "Hal",
    street: "",
    city: "",
    state: "",
    zip: "10001",
    country: "US",
  },
  countries: { US: "United States" },
  us_states: [],
  ca_provinces: [],
  used_card: { type: "visa", number: "**** **** **** 4242", expiration_date: "12/30", requires_mandate: false },
  used_paypal: null,
  recaptcha_key: null,
  paypal_client_id: "paypal-client-id",
  request_apple_pay_merchant_tokens: false,
  manage_session: "signed",
  scheduled_change: null,
  ...overrides,
});
const twoSeatsLater = { option_id: "seat", name: "Seat on our server", recurrence: "monthly", quantity: 2, price: 800 };

const messages = vi.fn();
const sent = (type: string) => messages.mock.calls.filter(([message]) => cast<{ type: string }>(message).type === type);

const Page = () => {
  const [, rerender] = React.useReducer((count: number) => count + 1, 0);
  inertia.rerender = rerender;
  return (
    <LoggedInUserProvider value={null}>
      <EmbeddedManage />
    </LoggedInUserProvider>
  );
};
const open = async (props: Record<string, unknown>, address = "/manage?manage_session=signed&embed=true") => {
  window.history.replaceState(null, "", address);
  inertia.props = inertia.serverProps = props;
  render(<Page />);
  // The server's total.
  await waitFor(() => expect(document.querySelector("[aria-busy=true]")).toBeNull());
};
const words = () => document.body.textContent;
const button = (name: string) => cast<HTMLButtonElement>(screen.getByRole("button", { name }));
const press = async (name: string) => {
  await waitFor(() => expect(button(name).disabled).toBe(false));
  await act(() => fireEvent.click(button(name)));
};
const updated = (next: Record<string, unknown>) => {
  mocks.updateSubscription.mockResolvedValue({ type: "done", message: "Updated", next: null });
  inertia.serverProps = next;
};

beforeEach(() => {
  vi.clearAllMocks();
  mocks.updateSubscription.mockReset();
  mocks.tax = 0;
  vi.spyOn(window.parent, "postMessage").mockImplementation(messages);
});
afterEach(cleanup);

describe("EmbeddedManage", () => {
  it("opens with the seats that the seller's app asks for, says what is paid and when, and tells the app when it is done", async () => {
    await open(pageProps(), "/manage?manage_session=signed&embed=true&quantity=5");

    expect(words()).toMatch(
      /TodayUS\$8\.08From .*US\$20 a monthA new month starts today\. US\$11\.92 off for unused time\./u,
    );
    expect(screen.queryByLabelText("Email address")).toBeNull();
    updated(pageProps({ subscription: { quantity: 5, price: 2000, original_price: 2000 } }));
    await press("Pay US$8.08");

    await waitFor(() => expect(sent("updated")).toHaveLength(1));
    expect(mocks.updateSubscription).toHaveBeenCalledExactlyOnceWith(
      expect.objectContaining({
        cardParams: null,
        manage_session: "signed",
        quantity: 5,
        perceived_price_cents: 2000,
        perceived_upgrade_price_cents: 808,
      }),
    );
    await waitFor(() => expect(words()).toContain("You paid US$8.08. You have 5 seats now."));
    expect(screen.getByLabelText("Seats")).toHaveProperty("value", "5");
    expect(button("Change membership").disabled).toBe(true);
    // The page needs its session and `embed` to open again, but not the number that it opened with.
    expect(window.location.search).toBe("?manage_session=signed&embed=true");
  });

  it("starts fewer seats with the next renewal, and shows the tax of a payment today", async () => {
    mocks.tax = 71;
    await open(pageProps());
    expect(words()).toContain("Renews every month until you cancel.");

    fireEvent.click(button("Fewer seats"));
    await waitFor(() => expect(button("Change to 2 seats").disabled).toBe(false));
    expect(words()).toMatch(/TodayUS\$0From Jan 30, 2099US\$8 a monthYou keep 3 seats until then\./u);

    fireEvent.change(screen.getByLabelText("Seats"), { target: { value: "5" } });
    await waitFor(() => expect(button("Pay US$8.79").disabled).toBe(false));
    expect(words()).toMatch(/Today with US\$0\.71 taxUS\$8\.79From .*US\$20 a month plus tax/u);
  });

  it("opens at the seats that are scheduled, and takes the change back when the buyer chooses the old number", async () => {
    await open(pageProps({ scheduled_change: twoSeatsLater }));

    expect(words()).toContain("Your membership changes to 2 seats on Jan 30, 2099. To keep 3 seats, choose 3.");
    expect(screen.getByLabelText("Seats")).toHaveProperty("value", "2");
    expect(button("Change membership").disabled).toBe(true);

    fireEvent.click(button("More seats"));
    updated(pageProps());
    await press("Keep 3 seats");
    await waitFor(() => expect(words()).toContain("Saved. You keep 3 seats."));
    expect(mocks.updateSubscription).toHaveBeenCalledExactlyOnceWith(
      expect.objectContaining({ quantity: 3, keep_current_plan: true, perceived_upgrade_price_cents: 0 }),
    );
  });

  it("saves a new card without scheduling the same change twice", async () => {
    await open(pageProps({ scheduled_change: twoSeatsLater }));
    expect(words()).toContain("Visa •••• 4242Expires 12/30");
    expect(words()).not.toContain("Card information");

    fireEvent.click(button("Change card"));
    expect(words()).toContain("New cardReplaces Visa •••• 4242");
    await screen.findByLabelText("Email address");
    updated(pageProps({ scheduled_change: twoSeatsLater }));
    await press("Save card");

    await waitFor(() =>
      expect(words()).toContain("Your new card is saved. Your membership changes to 2 seats on Jan 30, 2099."),
    );
    const [payload] = mocks.updateSubscription.mock.calls[0] ?? [];
    expect(payload).toMatchObject({ cardParams: mocks.newCard.cardParamsResult.cardParams, quantity: 3 });
    expect(payload).not.toHaveProperty("keep_current_plan");
  });

  it("runs one CAPTCHA before it saves a new card, and says above the button when the buyer closes it", async () => {
    const send = vi.fn(() =>
      Promise.resolve(new Response(JSON.stringify({ checkout_recaptcha_pass: "pass", card_attempts_left: 2 }))),
    );
    const saveCard: typeof getReusablePaymentMethodResult = async (_method, options) => {
      await cast<{ recaptcha: CardSetupRecaptcha }>(options).recaptcha.submit(send);
      return cast(mocks.newCard);
    };
    vi.mocked(getReusablePaymentMethodResult).mockImplementationOnce(saveCard).mockImplementationOnce(saveCard);
    mocks.executeRecaptcha.mockRejectedValueOnce(new RecaptchaCancelledError()).mockResolvedValueOnce("token");
    await open(pageProps({ recaptcha_key: "key", recaptcha_before_card_setup: true }));
    fireEvent.click(button("Change card"));
    await screen.findByLabelText("Email address");
    updated(pageProps());

    await press("Save card");
    expect((await screen.findByRole("alert")).textContent).toBe("The security check was closed.");
    expect(mocks.showAlert).not.toHaveBeenCalled();
    expect(send).not.toHaveBeenCalled();

    await press("Save card");
    await waitFor(() =>
      expect(mocks.updateSubscription).toHaveBeenCalledExactlyOnceWith(
        expect.objectContaining({ recaptchaPass: "pass", recaptchaResponse: null }),
      ),
    );
    expect(send).toHaveBeenCalledExactlyOnceWith({ "g-recaptcha-response": "token" });
    expect(mocks.executeRecaptcha).toHaveBeenCalledTimes(2);
  });

  it("asks for a contact field only when one is missing", async () => {
    await open(pageProps({ contact_info: { ...pageProps().contact_info, zip: "" } }), "/manage?quantity=5");
    expect(screen.queryByLabelText("ZIP code")).toBeNull();

    await press("Pay US$8.08");
    expect((await screen.findByLabelText("ZIP code")).getAttribute("aria-invalid")).toBe("true");
    expect(mocks.updateSubscription).not.toHaveBeenCalled();
  });

  it("says above the button why a payment failed, and not in a toast that covers the page", async () => {
    mocks.updateSubscription.mockResolvedValue({ type: "error", message: "Your card was <b>declined</b>." });
    await open(pageProps(), "/manage?quantity=5");
    await press("Pay US$8.08");

    expect((await screen.findByRole("alert")).textContent).toBe("Your card was declined.");
    await waitFor(() => expect(button("Pay US$8.08").disabled).toBe(false));
    expect(mocks.showAlert).not.toHaveBeenCalled();
    expect(sent("updated")).toHaveLength(0);

    fireEvent.click(button("Fewer seats"));
    expect(screen.queryByRole("alert")).toBeNull();
  });

  it("cancels after one question, and tells the app only when the server has done it", async () => {
    await open(pageProps(), "/manage?quantity=4");
    await press("Cancel membership");
    expect(words()).toContain("Cancel your membership?You keep 3 seats until Jan 30, 2099 and pay nothing more.");
    expect(document.activeElement?.textContent).toBe("Cancel your membership?");

    await press("Keep membership");
    expect(document.activeElement?.textContent).toBe("Cancel membership");
    expect(inertia.post).not.toHaveBeenCalled();

    await press("Cancel membership");
    // The form stays, hidden by a class that this test DOM has no styles for, so its button comes first.
    await act(() =>
      fireEvent.click(cast<HTMLElement>(screen.getAllByRole("button", { name: "Cancel membership" })[1])),
    );
    expect(inertia.post).toHaveBeenCalledExactlyOnceWith({ manage_session: "signed", embed: true });
    expect(sent("cancelled")).toHaveLength(0);

    inertia.serverProps = pageProps({ subscription: { alive: false, pending_cancellation: true } });
    act(() => inertia.respond());
    expect(sent("cancelled")).toHaveLength(1);
    expect(words()).toContain("Cancelled. You keep 3 seats until Jan 30, 2099.");
    expect(screen.queryByRole("button", { name: "Cancel membership" })).toBeNull();
    // It starts again with the seats that are paid, not with the number that the app asked for.
    await waitFor(() => expect(button("Restart membership").disabled).toBe(false));

    fireEvent.click(button("Fewer seats"));
    await waitFor(() => expect(button("Restart with 2 seats").disabled).toBe(false));
    fireEvent.change(screen.getByLabelText("Seats"), { target: { value: "5" } });
    updated(pageProps({ subscription: { quantity: 5, price: 2000, original_price: 2000 } }));
    await press("Restart and pay US$8.08");
    await waitFor(() => expect(sent("updated")).toHaveLength(1));
    expect(sent("cancelled")).toHaveLength(1);
  });

  it("says that the page has expired, once the server says so", async () => {
    mocks.updateSubscription.mockResolvedValue({ type: "error", message: "Expired", expired: true });
    await open(pageProps(), "/manage?quantity=5");
    inertia.serverProps = { expired: true };
    await press("Pay US$8.08");

    await waitFor(() => expect(words()).toBe("This page has expired. Open it again to make changes."));
    expect(sent("expired")).toHaveLength(1);
    expect(sent("cancelled")).toHaveLength(0);
  });

  it("keeps the saved PayPal account until the buyer wants a card, and offers no other account", async () => {
    await open(
      pageProps({ used_card: null, used_paypal: { visual: "hal@example.com", usable: true } }),
      "/manage?quantity=5",
    );
    expect(words()).toContain("PayPalhal@example.comUse a card");

    fireEvent.click(button("Use a card"));
    expect(words()).toContain("New cardReplaces PayPal");
    expect(words()).toContain("Card number, date and code");
    fireEvent.click(button("Keep PayPal"));
    updated(pageProps());
    await press("Pay US$8.08");
    await waitFor(() =>
      expect(mocks.updateSubscription).toHaveBeenCalledWith(expect.objectContaining({ cardParams: null, quantity: 5 })),
    );
  });

  it("keeps the last number while the field is empty, and stops at the seats that are left", async () => {
    const left = (quantity_left: number) => ({
      product: { options: [{ ...tier("seat", "Seat", 400), quantity_left }] },
    });
    await open(pageProps(left(6)));
    const field = screen.getByLabelText("Seats");

    fireEvent.change(field, { target: { value: "" } });
    expect(field).toHaveProperty("value", "");
    fireEvent.blur(field);
    expect(field).toHaveProperty("value", "3");
    fireEvent.change(field, { target: { value: "12" } });
    expect(field).toHaveProperty("value", "6");
    expect(button("More seats").disabled).toBe(true);
    fireEvent.change(field, { target: { value: "1" } });
    expect(button("Fewer seats").disabled).toBe(true);

    // The buyer can give seats back, and take them again, where none is left for others.
    cleanup();
    await open(pageProps(left(0)));
    expect(button("More seats").disabled).toBe(true);
    fireEvent.click(button("Fewer seats"));
    expect(screen.getByLabelText("Seats")).toHaveProperty("value", "2");
    expect(button("More seats").disabled).toBe(false);
  });

  it.each([
    [
      "a payment that is due",
      { subscription: { is_overdue_for_charge: true, prorated_discount_price_cents: 0 } },
      "A payment is due. Pay now to keep your membership.",
      "Pay US$12",
    ],
    [
      "an ended membership",
      { subscription: { alive: false, is_overdue_for_charge: true, end_time_of_subscription: "2020-01-30T12:00:00Z" } },
      "Your membership has ended.",
      "Restart and pay US$12",
    ],
    [
      "paused renewals",
      { subscription: { payment_method_update_required: true } },
      "Renewals are paused. You keep access. Change your card to resume.",
      "Change membership",
    ],
    [
      "a bank that has not confirmed the card",
      { subscription: { payment_method_confirmation_pending: true } },
      "Your bank is still confirming your card.",
      "Change membership",
    ],
    [
      "a gift without a card",
      { subscription: { is_gift: true }, used_card: null },
      "Your gift is paid until Jan 30, 2099. Add a card to keep it.",
      "Save card",
    ],
    [
      "a PayPal account that can't be charged",
      { used_card: null, used_paypal: { visual: "hal@example.com", usable: false } },
      "Your PayPal account (hal@example.com) can't be used here any more. Add a card.",
      "Save card",
    ],
    [
      "an older price",
      { subscription: { price: 900, original_price: 900, pre_discount_price: 900 } },
      "Your current plan is $3 a month, based on previous pricing.",
      "Change membership",
    ],
  ])("says it about %s", async (_, props, notice, label) => {
    await open(pageProps(props));
    expect(words()).toContain(notice);
    expect(button(label)).toBeTruthy();
  });

  it("changes only the card of an installment plan", async () => {
    await open(
      pageProps({
        product: { installment_plan: { number_of_installments: 3 }, recurrences: [], is_multiseat_license: false },
        subscription: { is_installment_plan: true, quantity: 1, remaining_charges_count: 2 },
      }),
    );
    expect(words()).toContain("2 payments left.");
    expect(screen.queryByLabelText("Seats")).toBeNull();
    expect(screen.queryByRole("button", { name: /^Cancel/u })).toBeNull();
    expect(button("Save card").disabled).toBe(true);
  });

  it("offers tiers and periods where the seller has several, with the seats beside them", async () => {
    await open(
      pageProps({
        product: {
          options: [tier("seat", "Basic", 400), tier("pro", "Pro", 900)],
          recurrences: [
            { id: "price-monthly", recurrence: "monthly", price_cents: 400 },
            { id: "price-yearly", recurrence: "yearly", price_cents: 4000 },
          ],
        },
      }),
    );
    expect(screen.getAllByLabelText("Seats")).toHaveLength(1);

    fireEvent.click(screen.getByRole("radio", { name: /Pro/u }));
    await waitFor(() => expect(button("Pay US$15.08").disabled).toBe(false));
    fireEvent.change(screen.getByLabelText("Recurrence"), { target: { value: "yearly" } });
    await waitFor(() => expect(button("Pay US$258.08").disabled).toBe(false));
    expect(words()).toContain("US$270 a yearA new year starts today. US$11.92 off for unused time.");
  });

  describe("the words for a change that waits for the renewal", () => {
    // Three seats of Pro at $90 a year.
    const yearlyPro = (scheduled_change: object | null = null, subscription: object = {}) =>
      pageProps({
        product: {
          options: [tier("basic", "Basic", 400), tier("pro", "Pro", 900)],
          recurrences: [
            { id: "price-monthly", recurrence: "monthly", price_cents: 400 },
            { id: "price-yearly", recurrence: "yearly", price_cents: 4000 },
          ],
        },
        subscription: {
          option_id: "pro",
          recurrence: "yearly",
          price: 27000,
          original_price: 27000,
          pre_discount_price: 27000,
          prorated_discount_price_cents: 26900,
          ...subscription,
        },
        scheduled_change,
      });
    const choose = {
      tier: () => fireEvent.click(screen.getByRole("radio", { name: /Basic/u })),
      period: () => fireEvent.change(screen.getByLabelText("Recurrence"), { target: { value: "monthly" } }),
      seats: () => fireEvent.change(screen.getByLabelText("Seats"), { target: { value: "1" } }),
    };
    const own = { option_id: "pro", name: "Pro", recurrence: "yearly", quantity: 3, price: 27000 };

    it.each([
      {
        what: "a cheaper tier",
        change: [choose.tier],
        scheduled: { ...own, option_id: "basic", name: "Basic", price: 12000 },
        label: "Change to Basic",
        kept: "Pro",
        notice: "Your membership changes to Basic on Jan 30, 2099. To keep Pro, choose Pro.",
      },
      {
        what: "a shorter period",
        change: [choose.period],
        scheduled: { ...own, recurrence: "monthly", price: 2700 },
        label: "Change to monthly",
        kept: "paying every year",
        notice: "Your membership changes to monthly on Jan 30, 2099. To keep paying every year, choose Yearly.",
      },
      {
        what: "fewer seats",
        change: [choose.seats],
        scheduled: { ...own, quantity: 1, price: 9000 },
        label: "Change to 1 seat",
        kept: "3 seats",
        notice: "Your membership changes to 1 seat on Jan 30, 2099. To keep 3 seats, choose 3.",
      },
      {
        what: "several at once",
        change: [choose.tier, choose.period, choose.seats],
        scheduled: { option_id: "basic", name: "Basic", recurrence: "monthly", quantity: 1, price: 400 },
        label: "Change membership",
        kept: "what you have",
        notice: "Your membership changes to Basic, monthly, 1 seat on Jan 30, 2099.",
      },
    ])("names $what", async ({ change, scheduled, label, kept, notice }) => {
      await open(yearlyPro());
      change.forEach((make) => make());
      await waitFor(() => expect(button(label).disabled).toBe(false));
      expect(words()).toContain(`You keep ${kept} until then.`);

      cleanup();
      await open(yearlyPro(scheduled));
      expect(document.querySelector("[role=status] p")?.textContent).toBe(notice);
      expect(words()).toContain(`You keep ${kept} until then.`);
      fireEvent.click(screen.getByRole("radio", { name: /Pro/u }));
      fireEvent.change(screen.getByLabelText("Recurrence"), { target: { value: "yearly" } });
      fireEvent.change(screen.getByLabelText("Seats"), { target: { value: "3" } });
      await waitFor(() => expect(button(`Keep ${kept}`).disabled).toBe(false));
    });

    it("names the seats alone, when a cancelled membership starts again", async () => {
      const cancelled = yearlyPro(null, { alive: false, pending_cancellation: true });
      const restarted = async (next: Record<string, unknown>, notice: string) => {
        updated(next);
        await press("Restart membership");
        await waitFor(() => expect(document.querySelector("[role=status] p")?.textContent).toBe(notice));
      };
      await open(cancelled);
      await restarted(yearlyPro(), "Your membership renews again.");

      cleanup();
      await open(cancelled);
      choose.seats();
      await waitFor(() => expect(button("Restart with 1 seat").disabled).toBe(false));
      choose.period();
      await waitFor(() => expect(button("Restart membership").disabled).toBe(false));
      fireEvent.change(screen.getByLabelText("Seats"), { target: { value: "3" } });
      await restarted(
        yearlyPro({ ...own, recurrence: "monthly", price: 2700 }),
        "Restarted. Your membership changes to monthly on Jan 30, 2099. To keep paying every year, choose Yearly.",
      );
    });

    it("names the price, where the buyer chooses it and changes nothing else", async () => {
      const ownPrice = (scheduled_change: object | null = null) =>
        pageProps({
          product: { options: [{ ...tier("seat", "Seat on our server", 400), is_pwyw: true }] },
          subscription: { price: 1500, original_price: 1500, pre_discount_price: 1500 },
          scheduled_change,
        });
      await open(ownPrice());
      fireEvent.change(screen.getByLabelText("Name a fair price:"), { target: { value: "4" } });
      await waitFor(() => expect(words()).toContain("You keep what you have until then."));
      expect(button("Change membership").disabled).toBe(false);

      cleanup();
      await open(ownPrice({ ...twoSeatsLater, quantity: 3, price: 1200 }));
      expect(document.querySelector("[role=status] p")?.textContent).toBe(
        "Your membership changes to US$12 a month on Jan 30, 2099.",
      );
      expect(button("Change membership").disabled).toBe(true);

      fireEvent.change(screen.getByLabelText("Name a fair price:"), { target: { value: "6" } });
      updated(ownPrice());
      await press("Pay US$6.08");
      await waitFor(() => expect(document.querySelector("[role=status] p")?.textContent).toBe("You paid US$6.08."));
    });
  });
});
