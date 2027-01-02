// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { type CardSetupRecaptcha } from "$app/data/card_setup_recaptcha";
import { getReusablePaymentMethodResult } from "$app/data/payment_method_result";
import EmbeddedManage from "$app/pages/Subscriptions/EmbeddedManage";
import { cast } from "$app/utils/cast";
import { ResponseError } from "$app/utils/request";

import { LoggedInUserProvider } from "$app/components/LoggedInUser";
import { RecaptchaCancelledError } from "$app/components/useRecaptcha";

vi.stubGlobal("Routes", new Proxy({}, { get: () => () => "#" }));
vi.stubGlobal("SSR", false);

// Stands in for Inertia's page host: a reload and a form keep the component and bring the server's new props.
const inertia = vi.hoisted(() => {
  const host = {
    props: {},
    serverProps: {},
    // The address that the router knows.
    url: "",
    rerender: () => {},
    respond: (options: { onFinish?: () => void } = {}) => {
      host.props = host.serverProps;
      host.rerender();
      options.onFinish?.();
    },
    reload: vi.fn((options?: { onFinish?: () => void }) => host.respond(options)),
    post: vi.fn((_form: object) => host.respond()),
    // The server answers a form with an address that has only what the server knows.
    visit: (
      form: object,
      options: { replace?: boolean; onBeforeUpdate?: (page: object) => void; onSuccess?: (page: object) => void },
    ) => {
      const answer = { url: "/manage?embed=true&manage_session=signed", props: host.serverProps };
      options.onBeforeUpdate?.(answer);
      if (options.replace) window.history.replaceState(null, "", answer.url);
      else window.history.pushState(null, "", answer.url);
      host.post(form);
      options.onSuccess?.({ props: host.props });
    },
    replace: ({ url }: { url: string }) => {
      host.url = url;
      window.history.replaceState(null, "", url);
    },
  };
  return host;
});
vi.mock("@inertiajs/react", () => ({
  usePage: () => ({ props: inertia.props }),
  useForm: (form: object) => {
    let data = form;
    return {
      transform: (change: (form: object) => object) => {
        data = change(form);
      },
      post: (_path: string, options: object) => inertia.visit(data, options),
    };
  },
  router: { reload: inertia.reload, replace: inertia.replace },
  Head: () => null,
}));

const mocks = vi.hoisted(() => ({
  updateSubscription: vi.fn(),
  confirmLineItem: vi.fn(),
  showAlert: vi.fn(),
  executeRecaptcha: vi.fn(),
  tax: 0,
  taxIsInPrice: false,
  totalFails: false,
  newCard: { type: "new", cardParamsResult: { type: "cc", cardParams: { status: "success", reusable: true } } },
  typeCard: (_event: object) => {},
}));
vi.mock("$app/data/subscription", () => ({ updateSubscription: mocks.updateSubscription }));
vi.mock("$app/data/purchase", () => ({ confirmLineItem: mocks.confirmLineItem }));
vi.mock("$app/data/customer_surcharge", async (importOriginal) => ({
  ...(await importOriginal<typeof import("$app/data/customer_surcharge")>()),
  getSurcharges: vi.fn(({ products }: { products: { price: number }[] }) =>
    mocks.totalFails
      ? Promise.reject(new ResponseError())
      : Promise.resolve({
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: products[0]?.price && !mocks.taxIsInPrice ? mocks.tax : 0,
          tax_included_cents: products[0]?.price && mocks.taxIsInPrice ? mocks.tax : 0,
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
  CardElement: ({ onReady, onChange }: { onReady: (element: object) => void; onChange: (event: object) => void }) => {
    mocks.typeCard = onChange;
    React.useEffect(() => {
      onReady({});
    }, []);
    return <div>Card number, date and code</div>;
  },
}));
vi.mock("$app/utils/stripe_loader", () => ({ getCheckoutStripeInstance: vi.fn(), getStripeInstance: vi.fn() }));
vi.mock("$app/components/DesignSettings", () => ({ useFont: () => ({ name: "Inter", url: "inter.woff2" }) }));
vi.mock("$app/components/useRecaptcha", () => ({
  useRecaptcha: ({ siteKey }: { siteKey: string | null }) => ({
    execute: (): unknown => mocks.executeRecaptcha(siteKey),
    container: null,
  }),
  RecaptchaDisclosure: () => null,
  RECAPTCHA_UNAVAILABLE_MESSAGE: "unavailable",
  RECAPTCHA_CANCELLED_MESSAGE: "The security check was closed.",
  RecaptchaUnavailableError: class extends Error {},
  RecaptchaCancelledError: class extends Error {},
}));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: mocks.showAlert, dismissAlert: vi.fn() }));

const tier = (id: string, name: string, cents: number, yearlyCents = cents * 10) => ({
  id,
  name,
  quantity_left: null,
  description: null,
  price_difference_cents: null,
  recurrence_price_values: {
    monthly: { price_cents: cents, suggested_price_cents: null },
    yearly: { price_cents: yearlyCents, suggested_price_cents: null },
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
    is_single_charge: false,
    is_in_free_trial: false,
    is_test: false,
    is_overdue_for_charge: false,
    payment_method_update_required: false,
    payment_method_confirmation_pending: false,
    is_gift: false,
    is_installment_plan: false,
    current_recurrence_available: true,
    cancellation_offer: null,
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
  card_setup_recaptcha_score_key: null,
  paypal_client_id: "paypal-client-id",
  request_apple_pay_merchant_tokens: false,
  manage_session: "signed",
  scheduled_change: null,
  ...overrides,
});
const twoSeatsLater = { option_id: "seat", name: "Seat on our server", recurrence: "monthly", quantity: 2, price: 800 };

// The payment that the buyer owes already is the one that this page still takes.
const overdue = { subscription: { is_overdue_for_charge: true, prorated_discount_price_cents: 0 } };
// Why the last press failed. The line about the payment that is due stays.
const refusals = () =>
  screen
    .queryAllByRole("alert")
    .map(({ textContent }) => textContent)
    .filter((text) => !text.startsWith("A payment is due."));
const askLabel = "Email me a link to confirm";
const restartLabel = "Email me a link to restart";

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
  inertia.url = window.location.href;
  inertia.props = inertia.serverProps = props;
  render(<Page />);
  // Where the page changes its address on its own, the router goes back to the one that it knows.
  if (window.location.href !== inertia.url) window.history.pushState(null, "", inertia.url);
  // The server's total.
  await waitFor(() => expect(document.querySelector("[aria-busy=true]")).toBeNull());
};
const words = () => document.body.textContent;
const button = (name: string) => cast<HTMLButtonElement>(screen.getByRole("button", { name }));
// The line above the main button, which a screen reader says with it.
const note = (name: string) =>
  document.getElementById(button(name).getAttribute("aria-describedby") ?? "")?.textContent;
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
  mocks.taxIsInPrice = false;
  mocks.totalFails = false;
  vi.spyOn(window.parent, "postMessage").mockImplementation(messages);
});
afterEach(cleanup);

describe("EmbeddedManage", () => {
  it("opens with the seats that the seller's app asks for, and asks the member by email before they pay more", async () => {
    await open(pageProps(), "/manage?manage_session=signed&embed=true&quantity=5");

    expect(words()).toMatch(/Due if you confirm todayUS\$8\.08After thatUS\$20 a monthEmail me a link/u);
    // The member pays on Gumroad's own page.
    expect(words()).not.toContain("4242");
    mocks.updateSubscription.mockResolvedValue({ type: "confirmation_sent", message: "We emailed a link to h*l." });
    await press(askLabel);

    await waitFor(() => expect(sent("confirmation_sent")).toHaveLength(1));
    expect(mocks.updateSubscription).toHaveBeenCalledExactlyOnceWith(
      expect.objectContaining({
        cardParams: null,
        manage_session: "signed",
        quantity: 5,
        perceived_price_cents: 2000,
        perceived_upgrade_price_cents: 808,
      }),
    );
    expect(sent("updated")).toHaveLength(0);
    await waitFor(() => expect(note("Email the link again")).toBe("We emailed a link to h*l."));
    expect(refusals()).toEqual([]);
    // The page needs its session and `embed` to open again, but not the number that it opened with.
    expect(window.location.search).toBe("?manage_session=signed&embed=true");

    await press("Email the link again");
    await waitFor(() => expect(sent("confirmation_sent")).toHaveLength(2));
    // The email is about another number.
    await waitFor(() => expect(button("More seats").disabled).toBe(false));
    fireEvent.click(button("More seats"));
    await waitFor(() => expect(button(askLabel).disabled).toBe(false));
    expect(words()).not.toContain("We emailed a link");
  });

  // $1 off each seat, for two more payments.
  const discount = {
    type: "fixed",
    cents: 100,
    product_ids: null,
    expires_at: null,
    minimum_quantity: null,
    duration_in_billing_cycles: null,
    minimum_amount_cents: null,
  };
  const discounted = {
    price: 900,
    original_price: 900,
    next_charge_price: 900,
    prorated_discount_price_cents: 894,
    discount,
    option_discounts: { seat: discount },
    remaining_discount: { payments: 2, regular_price: 1200 },
  };

  it("says what the member pays once their discount has ended when it asks them by email", async () => {
    mocks.tax = 31;
    await open(pageProps({ subscription: discounted }));
    expect(words()).not.toContain("your discount ends");

    fireEvent.click(button("More seats"));
    await waitFor(() => expect(button(askLabel).disabled).toBe(false));
    expect(words()).toMatch(
      /Due if you confirm today, including US\$0\.31 taxUS\$3\.37After thatUS\$12 a month plus tax/u,
    );
    expect(note(askLabel)).toBe("When your discount ends, you pay US$16 a month plus tax.");
  });

  it("says that the server asked where only the server knows that a discount gets smaller", async () => {
    const free = { ...discount, type: "percent", percents: 100, tiered: true };
    await open(
      pageProps({
        subscription: {
          ...discounted,
          price: 0,
          original_price: 0,
          prorated_discount_price_cents: 0,
          discount: free,
          option_discounts: { seat: free },
          remaining_discount: null,
        },
      }),
    );
    fireEvent.click(button("More seats"));
    mocks.updateSubscription.mockResolvedValue({ type: "confirmation_sent", message: "We emailed a link." });
    await press("Change to 4 seats");

    await waitFor(() => expect(note("Email the link again")).toBe("We emailed a link."));
    expect(sent("confirmation_sent")).toHaveLength(1);
    expect(sent("updated")).toHaveLength(0);
  });

  it("takes a payment that is due, and tells the app when it is done", async () => {
    await open(pageProps(overdue));
    expect(note("Pay US$12")).toBe("A new month starts today.");
    updated(pageProps());
    await press("Pay US$12");

    await waitFor(() => expect(sent("updated")).toHaveLength(1));
    expect(sent("confirmation_sent")).toHaveLength(0);
    await waitFor(() => expect(words()).toContain("You paid US$12."));
    expect(button("Change membership").disabled).toBe(true);
  });

  it("says once for the payment after a free trial when the membership charges a single time", async () => {
    await open(
      pageProps({ subscription: { is_in_free_trial: true, remaining_charges_count: 1, is_single_charge: true } }),
    );

    fireEvent.click(button("Fewer seats"));
    await waitFor(() => expect(words()).toMatch(/US\$8 once/u));
    expect(words()).not.toMatch(/US\$8 a month/u);
  });

  it("starts fewer seats with the next renewal, and shows the tax of a payment today", async () => {
    mocks.tax = 71;
    await open(pageProps());

    fireEvent.click(button("Fewer seats"));
    await waitFor(() => expect(button("Change to 2 seats").disabled).toBe(false));
    expect(words()).toMatch(/Due todayUS\$0From Jan 30, 2099US\$8 a monthYou keep 3 seats until then\./u);

    fireEvent.change(screen.getByLabelText("Seats"), { target: { value: "5" } });
    await waitFor(() => expect(button(askLabel).disabled).toBe(false));
    expect(words()).toMatch(
      /Due if you confirm today, including US\$0\.71 taxUS\$8\.79After thatUS\$20 a month plus tax/u,
    );
  });

  it("does not add tax to the price of the next payments when the price has the tax in it", async () => {
    mocks.tax = 135;
    mocks.taxIsInPrice = true;
    await open(pageProps());

    fireEvent.change(screen.getByLabelText("Seats"), { target: { value: "5" } });
    await waitFor(() => expect(button(askLabel).disabled).toBe(false));
    expect(words()).toMatch(/Due if you confirm today, including US\$1\.35 taxUS\$8\.08After thatUS\$20 a month/u);
    expect(words()).not.toContain("plus tax");
  });

  const single = { is_multiseat_license: false };
  const seat = tier("seat", "Seat on our server", 400);
  const tiers = { options: [seat, tier("pro", "Pro", 900)] };
  const periods = {
    recurrences: [
      { id: "price-monthly", recurrence: "monthly", price_cents: 400 },
      { id: "price-yearly", recurrence: "yearly", price_cents: 4000 },
    ],
  };
  const nothingYet = "No changes to save yet.";
  it.each([
    ["seats", {}, "Change membership", nothingYet],
    ["tiers", { product: { ...tiers, ...single } }, "Change membership", nothingYet],
    ["periods", { product: { ...periods, ...single } }, "Change membership", nothingYet],
    [
      "a price of their own",
      { product: { options: [{ ...seat, is_pwyw: true }], ...single } },
      "Change membership",
      nothingYet,
    ],
    ["only another card", { product: single }, "Save card", nothingYet],
    [
      "a card in place of PayPal",
      { product: single, used_card: null, used_paypal: { visual: "hal@example.com", usable: true } },
      "Save card",
      nothingYet,
    ],
    [
      "a card that brings the renewals back",
      { product: tiers, subscription: { payment_method_update_required: true } },
      "Save card",
      nothingYet,
    ],
    [
      "seats in a free trial",
      { subscription: { is_in_free_trial: true } },
      "Change membership",
      `Your free trial ends then. ${nothingYet}`,
    ],
    [
      "seats that wait already",
      { scheduled_change: twoSeatsLater },
      "Change membership",
      "You keep 3 seats until then. This change is already saved.",
    ],
    [
      "seats that wait and renewals that are paused",
      { scheduled_change: twoSeatsLater, subscription: { payment_method_update_required: true } },
      "Save card",
      `You keep 3 seats until then. ${nothingYet}`,
    ],
  ])("says why the main button is off, where the buyer can choose %s", async (_, props, label, reason) => {
    await open(pageProps(props));
    expect(button(label).disabled).toBe(true);
    expect(note(label)).toBe(reason);
  });

  it("turns the main button on with a new card, and says how the membership renews", async () => {
    await open(pageProps({ product: single }));
    fireEvent.click(button("Change card"));
    await waitFor(() => expect(button("Save card").disabled).toBe(false));
    expect(note("Save card")).toBe("Renews every month until you cancel.");
  });

  it("has no main button where there is nothing to pay and nothing to choose", async () => {
    await open(
      pageProps({
        product: { options: [tier("seat", "Free", 0)], ...single },
        subscription: { price: 0, original_price: 0, pre_discount_price: 0, prorated_discount_price_cents: 0 },
        used_card: null,
      }),
    );
    expect(words()).toMatch(/Due todayUS\$0Cancel membership$/u);
  });

  it("asks for the total again after a failure, also when nothing is changed", async () => {
    mocks.totalFails = true;
    window.history.replaceState(null, "", "/manage");
    inertia.props = pageProps();
    render(<Page />);
    await waitFor(() => expect(button("Try again").disabled).toBe(false));

    mocks.totalFails = false;
    await press("Try again");
    await waitFor(() => expect(button("Change membership").disabled).toBe(true));
    expect(mocks.updateSubscription).not.toHaveBeenCalled();
  });

  it("asks the member before it takes back a change to fewer seats", async () => {
    await open(pageProps({ scheduled_change: twoSeatsLater }));

    expect(words()).toContain("Your membership changes to 2 seats on Jan 30, 2099. To keep 3 seats, choose 3.");
    expect(screen.getByLabelText("Seats")).toHaveProperty("value", "2");
    expect(button("Change membership").disabled).toBe(true);

    fireEvent.click(button("More seats"));
    await waitFor(() => expect(words()).toContain("You keep 3 seats only if you confirm."));
    mocks.updateSubscription.mockResolvedValue({ type: "confirmation_sent", message: "We emailed a link." });
    await press(askLabel);
    await waitFor(() => expect(words()).toContain("We emailed a link."));
    expect(mocks.updateSubscription).toHaveBeenCalledExactlyOnceWith(
      expect.objectContaining({ quantity: 3, keep_current_plan: true, perceived_upgrade_price_cents: 0 }),
    );
  });

  it("takes back a dearer change at once", async () => {
    await open(pageProps({ scheduled_change: { ...twoSeatsLater, quantity: 4, price: 1600 } }));
    fireEvent.click(button("Fewer seats"));
    updated(pageProps());
    await press("Keep 3 seats");
    await waitFor(() => expect(words()).toContain("Saved. You keep 3 seats."));
    expect(sent("updated")).toHaveLength(1);
  });

  it("saves a new card without scheduling the same change twice", async () => {
    await open(pageProps({ scheduled_change: twoSeatsLater }));
    expect(words()).toContain("Visa •••• 4242Expires 12/30");
    expect(words()).not.toContain("Card information");

    fireEvent.click(button("Change card"));
    expect(words()).toContain("New cardReplaces Visa •••• 4242");
    await screen.findByLabelText("Email address");
    await waitFor(() => expect(note("Save card")).toBe("You keep 3 seats until then."));
    updated(pageProps({ scheduled_change: twoSeatsLater }));
    await press("Save card");

    await waitFor(() =>
      expect(words()).toContain("Your new card is saved. Your membership changes to 2 seats on Jan 30, 2099."),
    );
    const payload: unknown = mocks.updateSubscription.mock.calls[0]?.[0];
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

  it("saves a new card on the score key, and updates with the card on file on the challenge key", async () => {
    const props = {
      recaptcha_key: "challenge-key",
      recaptcha_before_card_setup: true,
      card_setup_recaptcha_score_key: "score-key",
    };
    vi.mocked(getReusablePaymentMethodResult).mockImplementationOnce(async (_method, options) => {
      await cast<{ recaptcha: CardSetupRecaptcha }>(options).recaptcha.submit(() =>
        Promise.resolve(new Response(JSON.stringify({ checkout_recaptcha_pass: "pass", card_attempts_left: 2 }))),
      );
      return cast(mocks.newCard);
    });
    mocks.executeRecaptcha.mockReset().mockResolvedValue("token");
    mocks.updateSubscription.mockResolvedValue({ type: "error", message: "Your card was declined." });
    await open(pageProps(props));
    fireEvent.click(button("Change card"));
    await screen.findByLabelText("Email address");
    await press("Save card");
    await waitFor(() => expect(mocks.updateSubscription).toHaveBeenCalledOnce());
    expect(mocks.executeRecaptcha.mock.calls).toEqual([["score-key"]]);

    cleanup();
    mocks.executeRecaptcha.mockClear();
    await open(pageProps({ ...overdue, ...props }));
    await press("Pay US$12");
    await waitFor(() => expect(mocks.updateSubscription).toHaveBeenCalledTimes(2));
    expect(mocks.executeRecaptcha.mock.calls).toEqual([["challenge-key"]]);
  });

  it("asks for a contact field only when one is missing", async () => {
    await open(pageProps({ ...overdue, contact_info: { ...pageProps().contact_info, zip: "" } }));
    expect(screen.queryByLabelText("ZIP code")).toBeNull();

    await press("Pay US$12");
    expect((await screen.findByLabelText("ZIP code")).getAttribute("aria-invalid")).toBe("true");
    expect(mocks.updateSubscription).not.toHaveBeenCalled();
  });

  it("says above the button why a payment failed, and not in a toast that covers the page", async () => {
    mocks.updateSubscription.mockResolvedValue({ type: "error", message: "Your card was <b>declined</b>." });
    await open(pageProps(overdue));
    await press("Pay US$12");

    await waitFor(() => expect(refusals()).toEqual(["Your card was declined."]));
    await waitFor(() => expect(button("Pay US$12").disabled).toBe(false));
    expect(mocks.showAlert).not.toHaveBeenCalled();
    expect(sent("updated")).toHaveLength(0);

    fireEvent.click(button("Fewer seats"));
    expect(refusals()).toEqual([]);
  });

  describe("when the card is refused", () => {
    const refused = { type: "error", message: "Your card was declined.", cardRefused: true };
    // The part of the form that is marked, with the words why.
    const marked = () => document.querySelector(".danger")?.textContent;

    it("marks the saved card and says why there, and nowhere else", async () => {
      mocks.updateSubscription.mockResolvedValue(refused);
      await open(pageProps(overdue));
      await press("Pay US$12");

      await waitFor(() => expect(refusals()).toEqual(["Your card was declined."]));
      expect(marked()).toBe("Visa •••• 4242Expires 12/30Change cardYour card was declined.");
      await waitFor(() => expect(button("Pay US$12").disabled).toBe(false));
      expect(mocks.showAlert).not.toHaveBeenCalled();

      await press("Change card");
      expect(refusals()).toEqual([]);
      expect(marked()).toBeUndefined();
    });

    it("marks the fields of a new card until the buyer types another one", async () => {
      mocks.updateSubscription.mockResolvedValue(refused);
      await open(pageProps());
      await press("Change card");
      await press("Save card");

      await waitFor(() => expect(refusals()).toEqual(["Your card was declined."]));
      expect(marked()).toContain("Card number, date and code");
      expect(screen.getByLabelText("Card information").getAttribute("aria-invalid")).toBe("true");

      act(() => mocks.typeCard({}));
      expect(refusals()).toEqual([]);
      expect(screen.getByLabelText("Card information").getAttribute("aria-invalid")).toBe("false");
    });

    it("drops the words with the next try and with another choice", async () => {
      mocks.updateSubscription.mockResolvedValue(refused);
      await open(pageProps(overdue));
      await press("Pay US$12");
      await waitFor(() => expect(refusals()).toHaveLength(1));

      mocks.updateSubscription.mockResolvedValue({ type: "error", message: "Sorry, something went wrong." });
      await press("Pay US$12");
      await waitFor(() => expect(refusals()).toEqual(["Sorry, something went wrong."]));
      expect(marked()).toBeUndefined();

      mocks.updateSubscription.mockResolvedValue(refused);
      await press("Pay US$12");
      await waitFor(() => expect(refusals()).toEqual(["Your card was declined."]));
      fireEvent.click(button("Fewer seats"));
      await waitFor(() => expect(refusals()).toEqual([]));
    });

    it("marks the card also when the bank refuses it in its own check", async () => {
      const purchase = { id: "purchase", stripe_connect_account_id: null };
      mocks.updateSubscription.mockResolvedValue({ type: "requires_card_action", client_secret: "secret", purchase });
      mocks.confirmLineItem.mockResolvedValue({
        success: false,
        error_message: "Your bank did not approve this payment.",
        card_refused: true,
      });
      await open(pageProps(overdue));
      await press("Pay US$12");

      await waitFor(() => expect(refusals()).toEqual(["Your bank did not approve this payment."]));
      expect(marked()).toContain("Visa •••• 4242");
    });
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
    await waitFor(() => expect(button(restartLabel).disabled).toBe(false));
    expect(words()).toContain("Due if you restart today");
    expect(screen.getByLabelText("Seats")).toHaveProperty("value", "3");
    // A restart waits for the member too, also with fewer seats.
    fireEvent.click(button("Fewer seats"));
    await waitFor(() => expect(button(restartLabel).disabled).toBe(false));
  });

  it("says about a cancellation only that, after a payment", async () => {
    await open(pageProps(overdue));
    updated(pageProps());
    await press("Pay US$12");
    await waitFor(() => expect(words()).toContain("You paid US$12."));

    inertia.serverProps = pageProps({ subscription: { alive: false, pending_cancellation: true } });
    act(() => inertia.respond());
    expect(document.querySelector("[role=status] p")?.textContent).toBe(
      "Cancelled. You keep 3 seats until Jan 30, 2099.",
    );
  });

  describe("when the seller offers a lower price to a member who cancels", () => {
    const offered = { cancellation_offer: { plan_revision: "first", price: 900, regular_price: 1200, payments: 2 } };
    const openOffer = async (address?: string) => {
      await open(pageProps({ subscription: offered }), address);
      await press("Cancel membership");
    };

    it("says it with the question, and tells the app once the server has saved the new price", async () => {
      const address = "/manage?manage_session=signed&embed=true#appearance=night";
      await openOffer(address);
      const steps = window.history.length;
      expect(words()).toContain(
        "Cancel your membership?You keep 3 seats until Jan 30, 2099 and pay nothing more.If you stay, your next 2 payments, from Jan 30, 2099, are US$9 instead of US$12. After that, you pay US$12 a month again.",
      );
      await press("Back");
      expect(document.activeElement?.textContent).toBe("Cancel membership");
      expect(inertia.post).not.toHaveBeenCalled();

      await press("Cancel membership");
      inertia.serverProps = { ...pageProps({ subscription: discounted }), offer_accepted: true };
      await press("Keep it for US$9 a month");
      expect(inertia.post).toHaveBeenCalledExactlyOnceWith({
        manage_session: "signed",
        embed: true,
        price_cents: 900,
        payments: 2,
        plan_revision: "first",
      });
      expect(sent("updated")).toHaveLength(1);
      expect(sent("cancelled")).toHaveLength(0);
      await waitFor(() => expect(words()).toContain("Saved. Your next payment, on Jan 30, 2099, is US$9."));
      expect(screen.queryByRole("heading", { name: /^Cancel your/u })).toBeNull();
      expect(window.location.href).toBe(new URL(address, window.location.origin).href);
      expect(window.history.length).toBe(steps);
    });

    it("does not announce an update when a different plan costs the old offer price", async () => {
      await openOffer();
      inertia.serverProps = pageProps({ subscription: { price: 900, next_charge_price: 900 } });
      await press("Keep it for US$9 a month");
      expect(sent("updated")).toHaveLength(0);
      expect(words()).not.toContain("Saved.");
      expect(screen.getByRole("alert").textContent).toBe("This offer is no longer available.");
    });

    // The frame gets no cookies, so the server's own message never arrives.
    it("says so and tells the app nothing when the server refuses the offer", async () => {
      const buttons = () => screen.getAllByRole("button").map(({ textContent }) => textContent);
      await openOffer();
      await press("Keep it for US$9 a month");
      expect(screen.getByRole("alert").textContent).toBe("We couldn't save this. Please try again.");

      const changed = { cancellation_offer: { ...offered.cancellation_offer, price: 1000 } };
      inertia.serverProps = pageProps({ subscription: changed });
      await press("Keep it for US$9 a month");
      expect(screen.getByRole("alert").textContent).toBe("This offer just changed. Check it and try again.");
      expect(words()).toContain("your next 2 payments, from Jan 30, 2099, are US$10 instead of US$12.");
      expect(buttons().slice(-3)).toEqual(["Keep it for US$10 a month", "Cancel membership", "Back"]);

      inertia.serverProps = pageProps();
      await press("Keep it for US$10 a month");
      expect(screen.getByRole("alert").textContent).toBe("This offer is no longer available.");
      // A second press on the same place keeps the membership.
      expect(buttons().slice(-2)).toEqual(["Keep membership", "Cancel membership"]);
      expect(sent("updated")).toHaveLength(0);
      expect(words()).not.toContain("Saved.");

      await press("Keep membership");
      await press("Cancel membership");
      expect(screen.queryByRole("alert")).toBeNull();
    });

    it("still cancels for a member who wants to go", async () => {
      await openOffer();
      inertia.serverProps = pageProps({ subscription: { alive: false, pending_cancellation: true } });
      await act(() =>
        fireEvent.click(cast<HTMLElement>(screen.getAllByRole("button", { name: "Cancel membership" })[1])),
      );

      expect(inertia.post).toHaveBeenCalledExactlyOnceWith({ manage_session: "signed", embed: true });
      expect(sent("cancelled")).toHaveLength(1);
      expect(sent("updated")).toHaveLength(0);
    });
  });

  it("opens at the question whether to cancel, when the app asks for it, and asks only once", async () => {
    const steps = window.history.length;
    await open(pageProps(), "/manage?manage_session=signed&embed=true&quantity=5&step=cancel");
    expect(words()).toContain("Cancel your membership?You keep 3 seats until Jan 30, 2099 and pay nothing more.");
    // A reload of the frame does not ask again, and "Back" leaves the app's page.
    expect(window.location.search).toBe("?manage_session=signed&embed=true");
    expect(window.history.length).toBe(steps);
    // The buyer pressed nothing in the frame yet, so the focus stays in the app around it.
    expect(document.activeElement).toBe(document.body);
    expect(inertia.post).not.toHaveBeenCalled();

    await press("Keep membership");
    expect(words()).not.toContain("Cancel your membership?");
    expect(document.activeElement?.textContent).toBe("Cancel membership");
    expect(screen.getByLabelText("Seats")).toHaveProperty("value", "5");
    fireEvent.change(screen.getByLabelText("Seats"), { target: { value: "2" } });
    updated(pageProps({ scheduled_change: twoSeatsLater }));
    await press("Change to 2 seats");
    await waitFor(() => expect(words()).toContain("Saved. Your membership changes to 2 seats on Jan 30, 2099."));
    expect(words()).not.toContain("Cancel your membership?");
  });

  it.each([
    ["ends already", { alive: false, pending_cancellation: true }],
    ["is an installment plan", { is_installment_plan: true, remaining_charges_count: 2 }],
  ])("opens as usual where the app asks to cancel what %s", async (_what, subscription) => {
    await open(pageProps({ subscription }), "/manage?step=cancel");

    expect(screen.queryByRole("heading", { name: /^Cancel your/u })).toBeNull();
    expect(screen.queryByRole("button", { name: /^(?:Cancel|Keep) /u })).toBeNull();
  });

  it("keeps its address after a cancellation, and adds no step to the history of the app's page", async () => {
    const look = encodeURIComponent(JSON.stringify({ theme: "night" }));
    const address = `/manage?manage_session=signed&embed=true&noun=subscription#appearance=${look}`;
    await open(pageProps(), address);
    const steps = window.history.length;
    await press("Cancel subscription");
    inertia.serverProps = pageProps({ subscription: { alive: false, pending_cancellation: true } });
    await act(() =>
      fireEvent.click(cast<HTMLElement>(screen.getAllByRole("button", { name: "Cancel subscription" })[1])),
    );

    await waitFor(() => expect(button(restartLabel).disabled).toBe(false));
    expect(window.location.href).toBe(new URL(address, window.location.origin).href);
    expect(window.history.length).toBe(steps);
  });

  it("says subscription, when the seller's app does", async () => {
    await open(pageProps(), "/manage?manage_session=signed&embed=true&quantity=5&noun=subscription");
    expect(button("Cancel subscription").disabled).toBe(false);
    // The server knows only its own word.
    mocks.updateSubscription.mockResolvedValue({
      type: "error",
      message: "Your membership has changed. Refresh the page and try again.",
    });
    await press(askLabel);
    await waitFor(() => expect(refusals()).toEqual(["Your subscription has changed. Refresh the page and try again."]));

    await press("Cancel subscription");
    expect(words()).toContain("Cancel your subscription?");
    expect(button("Keep subscription").disabled).toBe(false);
    inertia.serverProps = pageProps({ subscription: { alive: false, pending_cancellation: true } });
    act(() => inertia.respond());
    await waitFor(() => expect(button(restartLabel).disabled).toBe(false));
    expect(words()).not.toMatch(/membership/iu);
    // A reload of the frame keeps the word.
    expect(window.location.search).toBe("?manage_session=signed&embed=true&noun=subscription");
  });

  it("takes no other word from the link", async () => {
    await open(pageProps(), "/manage?noun=trap");
    expect(button("Cancel membership").disabled).toBe(false);
    cleanup();

    await open(
      pageProps({ subscription: { is_installment_plan: true, remaining_charges_count: 2 } }),
      "/manage?noun=subscription",
    );
    expect(button("Change installment plan").disabled).toBe(true);
    expect(words()).not.toMatch(/subscription/u);
  });

  it("says that the page has expired, once the server says so", async () => {
    mocks.updateSubscription.mockResolvedValue({ type: "error", message: "Expired", expired: true });
    await open(pageProps(), "/manage?quantity=5");
    inertia.serverProps = { expired: true };
    await press(askLabel);

    await waitFor(() => expect(words()).toBe("This page has expired. Open it again to make changes."));
    expect(sent("expired")).toHaveLength(1);
    expect(sent("cancelled")).toHaveLength(0);
  });

  it.each([
    ["/manage", { ended: "ended", is_installment_plan: false }, "This membership has ended."],
    ["/manage?noun=subscription", { ended: "ended", is_installment_plan: false }, "This subscription has ended."],
    ["/manage", { ended: "ended", is_installment_plan: true }, "This installment plan has ended."],
    ["/manage", { ended: "paid_off", is_installment_plan: true }, "This installment plan is paid off."],
  ])("says at %s that nothing is left to manage", async (address, props, text) => {
    await open(props, address);

    expect(words()).toBe(text);
    expect(sent("ended")).toHaveLength(1);
    expect(sent("expired")).toHaveLength(0);
  });

  it("keeps the saved PayPal account until the buyer wants a card, and offers no other account", async () => {
    await open(pageProps({ ...overdue, used_card: null, used_paypal: { visual: "hal@example.com", usable: true } }));
    expect(words()).toContain("PayPalhal@example.comUse a card");

    fireEvent.click(button("Use a card"));
    expect(words()).toContain("New cardReplaces PayPal");
    expect(words()).toContain("Card number, date and code");
    fireEvent.click(button("Keep PayPal"));
    updated(pageProps());
    await press("Pay US$12");
    await waitFor(() =>
      expect(mocks.updateSubscription).toHaveBeenCalledWith(expect.objectContaining({ cardParams: null, quantity: 3 })),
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
      restartLabel,
    ],
    [
      "paused renewals",
      { subscription: { payment_method_update_required: true } },
      "Renewals are paused. You keep access. Change your card to resume.",
      "Save card",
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
      "Your current plan is US$3 a month, based on previous pricing.",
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
    expect(note("Save card")).toBe("2 payments left. No changes to save yet.");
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
    // One form of the dollar sign on the whole page.
    expect(words()).toContain("ProUS$9 a month");
    expect(words().replaceAll("US$", "")).not.toContain("$");

    fireEvent.click(screen.getByRole("radio", { name: /Pro/u }));
    await waitFor(() => expect(words()).toContain("Due if you confirm todayUS$15.08"));
    fireEvent.change(screen.getByLabelText("Billing period"), { target: { value: "yearly" } });
    await waitFor(() => expect(words()).toContain("Due if you confirm todayUS$258.08After thatUS$270 a year"));
  });

  describe("the words for a change that waits for the renewal", () => {
    // Three seats of Pro at $90 a year, which costs no less for a month than a monthly payment does.
    const yearlyPro = (scheduled_change: object | null = null) =>
      pageProps({
        product: {
          options: [tier("basic", "Basic", 300, 4000), tier("pro", "Pro", 700, 9000)],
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
        },
        scheduled_change,
      });
    const choose = {
      tier: () => fireEvent.click(screen.getByRole("radio", { name: /Basic/u })),
      period: () => fireEvent.change(screen.getByLabelText("Billing period"), { target: { value: "monthly" } }),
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
        notice: "Your membership changes to Basic on Jan 30, 2099. To keep what you have, choose Pro.",
      },
      {
        what: "a shorter period",
        change: [choose.period],
        scheduled: { ...own, recurrence: "monthly", price: 2100 },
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
        scheduled: { option_id: "basic", name: "Basic", recurrence: "monthly", quantity: 1, price: 300 },
        label: "Change membership",
        kept: "what you have",
        notice:
          "Your membership changes to Basic, monthly, 1 seat on Jan 30, 2099. To keep what you have, choose Pro, yearly, 3 seats.",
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
      fireEvent.change(screen.getByLabelText("Billing period"), { target: { value: "yearly" } });
      fireEvent.change(screen.getByLabelText("Seats"), { target: { value: "3" } });
      await waitFor(() => expect(button(askLabel).disabled).toBe(false));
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
      await waitFor(() => expect(words()).toContain("Due if you confirm todayUS$6.08"));
      expect(button(askLabel).disabled).toBe(false);

      // The seller's page may open it with the seats that the buyer has: they come with the price of today.
      cleanup();
      await open(ownPrice({ ...twoSeatsLater, price: 1200 }), "/manage?quantity=3");
      expect(screen.getByLabelText("Name a fair price:")).toHaveProperty("value", "5");
      expect(button(askLabel).disabled).toBe(false);
      await press("Fewer seats");
      expect(screen.getByLabelText("Name a fair price:")).toHaveProperty("value", "6");
    });
  });
});
