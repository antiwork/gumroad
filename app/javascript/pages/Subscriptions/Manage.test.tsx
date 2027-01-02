// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { getSurcharges } from "$app/data/customer_surcharge";
import { getReusablePaymentMethodResult } from "$app/data/payment_method_result";
import SubscriptionsManage from "$app/pages/Subscriptions/Manage";

import { getApplePayRecurringPaymentRequest } from "$app/components/Checkout/applePayRecurringPaymentRequest";
import { LoggedInUserProvider } from "$app/components/LoggedInUser";
import { showAlert } from "$app/components/server-components/Alert";

vi.mock("$app/components/Checkout/applePayRecurringPaymentRequest", { spy: true });
vi.stubGlobal("Routes", new Proxy({}, { get: () => () => "#" }));
vi.stubGlobal("SSR", false);

// Stands in for Inertia's page host. Matches @inertiajs/core 2.3.13: `reload` always preserves
// component state, and any other visit remounts the page unless it asks to preserve state.
const inertia = vi.hoisted(() => {
  const host: {
    props: Record<string, unknown>;
    serverProps: Record<string, unknown>;
    key: number;
    rerender: () => void;
    respond: (preserveState: boolean) => void;
    reload: () => void;
    visit: (url: string, options?: { preserveState?: boolean }) => void;
    post: (form: object) => void;
  } = {
    props: {},
    serverProps: {},
    key: 0,
    rerender: () => {},
    respond(preserveState) {
      host.props = host.serverProps;
      if (!preserveState) host.key += 1;
      host.rerender();
    },
    reload: vi.fn(() => host.respond(true)),
    visit: vi.fn((_url: string, options?: { preserveState?: boolean }) =>
      host.respond(options?.preserveState === true),
    ),
    post: vi.fn(),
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
      post: (
        _path: string,
        { preserveState, onSuccess }: { preserveState?: (page: object) => boolean; onSuccess?: (page: object) => void },
      ) => {
        const page = { props: inertia.serverProps };
        inertia.post(data);
        inertia.respond(preserveState?.(page) ?? false);
        onSuccess?.(page);
      },
    };
  },
  router: {
    reload: inertia.reload,
    visit: inertia.visit,
    get: vi.fn(),
  },
}));

const mocks = vi.hoisted(() => ({
  updateSubscription: vi.fn(),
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
      tax_cents: 0,
      tax_included_cents: 0,
      subtotal: products[0]?.price ?? 0,
      buyer_currency_quote: null,
    }),
  ),
}));
vi.mock("$app/data/payment_method_result", () => ({
  getPaymentMethodResult: vi.fn(() => Promise.resolve(mocks.newCard)),
  getReusablePaymentMethodResult: vi.fn(() => Promise.resolve(mocks.newCard)),
  getPaymentRequestPaymentMethodResult: vi.fn(),
  getReusablePaymentRequestPaymentMethodResult: vi.fn(),
}));
vi.mock("@stripe/react-stripe-js", () => ({ useStripe: () => null }));
vi.mock("@paypal/paypal-js", () => ({
  loadScript: () => Promise.resolve({ Buttons: () => ({ render: vi.fn() }) }),
}));
vi.mock("$app/data/paypal", () => ({ createBillingAgreement: vi.fn(), createBillingAgreementToken: vi.fn() }));
vi.mock("$app/data/braintree_client_token_data", () => ({ useBraintreeToken: () => ({ type: "not-available" }) }));
vi.mock("$app/utils/stripe_loader", () => ({ getCheckoutStripeInstance: vi.fn(), getStripeInstance: vi.fn() }));
vi.mock("$app/components/Checkout/CreditCardInput", () => ({
  CreditCardInput: ({
    savedCreditCard,
    useSavedCard,
    error,
    onReady,
  }: {
    savedCreditCard: { number: string } | null;
    useSavedCard: boolean;
    error?: string;
    onReady: (element: object) => void;
  }) => {
    React.useEffect(() => {
      onReady({});
    }, [onReady]);
    return (
      <>
        {savedCreditCard && useSavedCard ? <div aria-label="Saved credit card">{savedCreditCard.number}</div> : null}
        <div aria-label="Card error">{error}</div>
      </>
    );
  },
  StripeElementsProvider: ({ children }: { children: React.ReactNode }) => children,
}));
vi.mock("$app/components/useRecaptcha", () => ({
  useRecaptcha: () => ({ execute: vi.fn(), container: null }),
  RecaptchaDisclosure: () => null,
  RECAPTCHA_UNAVAILABLE_MESSAGE: "unavailable",
  RecaptchaUnavailableError: class extends Error {},
  RecaptchaCancelledError: class extends Error {},
}));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn(), dismissAlert: vi.fn() }));

const pageProps = (overrides: Record<string, unknown> = {}) => ({
  product: {
    id: "product-id",
    permalink: "membership",
    name: "Synthetic membership",
    native_type: "membership",
    require_shipping: false,
    custom_fields: [],
    supports_paypal: "native",
    paypal_card_funding_disabled: false,
    link_disabled: false,
    creator: { id: "seller-id", name: "Seller", profile_url: "", avatar_url: "" },
    currency_code: "usd",
    options: [],
    price_cents: 500,
    is_tiered_membership: false,
    is_legacy_subscription: false,
    is_multiseat_license: false,
    recurrences: [{ id: "price-monthly", recurrence: "monthly", price_cents: 500 }],
    pwyw: null,
    installment_plan: null,
    exchange_rate: 1,
    shippable_country_codes: [],
  },
  subscription: {
    id: "subscription-id",
    recurrence: "monthly",
    option_id: null,
    price: 500,
    original_price: 500,
    pre_discount_price: 500,
    quantity: 1,
    alive: true,
    pending_cancellation: false,
    prorated_discount_price_cents: 0,
    discount: null,
    option_discounts: {},
    end_time_of_subscription: "2099-01-01T00:00:00Z",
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
  },
  contact_info: {
    email: "buyer@example.com",
    full_name: "Buyer",
    street: "",
    city: "",
    state: "",
    zip: "10001",
    country: "US",
  },
  countries: { US: "United States" },
  us_states: [],
  ca_provinces: [],
  used_card: null,
  used_paypal: { visual: "paypal-buyer@example.com", usable: true },
  recaptcha_key: null,
  card_setup_recaptcha_score_key: null,
  paypal_client_id: "paypal-client-id",
  request_apple_pay_merchant_tokens: false,
  manage_session: null,
  scheduled_change: null,
  ...overrides,
});

const InertiaHost = () => {
  const [, rerender] = React.useReducer((count: number) => count + 1, 0);
  inertia.rerender = rerender;
  return <SubscriptionsManage key={inertia.key} />;
};

const renderManage = (props: Record<string, unknown>) => {
  inertia.props = props;
  inertia.serverProps = props;
  inertia.key = 0;
  return render(
    <LoggedInUserProvider value={null}>
      <InertiaHost />
    </LoggedInUserProvider>,
  );
};

const subscription = (overrides: Record<string, unknown> = {}) => ({ ...pageProps().subscription, ...overrides });
const giftSubscription = subscription({ is_gift: true, successful_purchases_count: 1 });
const savedCard = { type: "visa", number: "**** 4242", expiration_date: "12/30", requires_mandate: false };
const giftWarning = /Add your own payment method below to ensure that your membership renews/u;
const unavailableWarning = () => screen.queryByText(/It can't be used for this membership anymore/u);
const savedPayPalRadio = () => screen.queryByRole("radio", { name: /^PayPal · /u });

const submitUpdate = async () => {
  const update = await screen.findByRole("button", { name: "Update membership" });
  await waitFor(() => expect(update).toHaveProperty("disabled", false));
  fireEvent.click(update);
};

describe("SubscriptionsManage saved payment method", () => {
  beforeEach(() => {
    mocks.updateSubscription.mockReset();
    vi.mocked(showAlert).mockClear();
  });
  afterEach(cleanup);

  it("shows no charge when the member restarts before the current period ends", async () => {
    renderManage(pageProps({ subscription: subscription({ alive: false, next_charge_price: 700 }) }));
    expect(
      await screen.findByText(
        /You won't pay anything today. Your next payment is \$7 on .*209[89]. We bill you monthly./u,
      ),
    ).toBeTruthy();
    expect(screen.getByRole("button", { name: "Restart membership" })).toBeTruthy();
  });

  it("submits new payment details after the creator cancels, even when nothing is due", async () => {
    mocks.updateSubscription.mockResolvedValue({ type: "done", message: "Restarted", next: null });
    renderManage(
      pageProps({
        subscription: subscription({ alive: false, requires_new_payment_method: true, next_charge_price: 0, price: 0 }),
        used_paypal: null,
      }),
    );

    const button = await screen.findByRole("button", { name: "Restart membership" });
    await waitFor(() => expect(button).toHaveProperty("disabled", false));
    fireEvent.click(button);
    await waitFor(() =>
      expect(mocks.updateSubscription).toHaveBeenCalledWith(
        expect.objectContaining({
          cardParams: mocks.newCard.cardParamsResult.cardParams,
          perceived_upgrade_price_cents: 0,
        }),
      ),
    );
  });

  it("runs the CAPTCHA again and resubmits the same card when the pass from the card setup has expired", async () => {
    mocks.updateSubscription
      .mockResolvedValueOnce({ type: "recaptcha-required" })
      .mockResolvedValueOnce({ type: "done", message: "Updated", next: null });
    renderManage(pageProps());

    fireEvent.click(screen.getByRole("radio", { name: "Card" }));
    await submitUpdate();

    await waitFor(() => expect(mocks.updateSubscription).toHaveBeenCalledTimes(2));
    expect(mocks.updateSubscription).toHaveBeenLastCalledWith(
      expect.objectContaining({ cardParams: mocks.newCard.cardParamsResult.cardParams, recaptchaPass: null }),
    );
  });

  it("shows the paid renewal when a member returns during a trial", async () => {
    renderManage(
      pageProps({
        subscription: subscription({ alive: false, is_in_free_trial: true, price: 0, next_charge_price: 700 }),
      }),
    );
    expect(
      await screen.findByText(
        /You won't pay anything today. Your next payment is \$7 on .*209[89]. We bill you monthly./u,
      ),
    ).toBeTruthy();
  });

  it("discloses the first paid renewal after a free cycle", async () => {
    renderManage(
      pageProps({
        request_apple_pay_merchant_tokens: true,
        subscription: subscription({
          alive: false,
          price: 0,
          next_charge_price: 0,
          remaining_discount: { payments: 1, regular_price: 500 },
        }),
      }),
    );
    expect(await screen.findByText(/Your next renewal is free. After that, you pay \$5 a month./u)).toBeTruthy();
    const regularBilling: unknown = expect.objectContaining({ amount: 500 });
    expect(getApplePayRecurringPaymentRequest).toHaveReturnedWith(expect.objectContaining({ regularBilling }));
  });

  it("requires payment details when the overdue cycle is free and later renewals are paid", async () => {
    renderManage(
      pageProps({
        product: {
          ...pageProps().product,
          price_cents: 0,
          recurrences: [{ id: "monthly", recurrence: "monthly", price_cents: 0 }],
        },
        subscription: subscription({
          alive: false,
          price: 0,
          is_overdue_for_charge: true,
          remaining_discount: { payments: 1, regular_price: 500 },
        }),
        used_card: savedCard,
        used_paypal: null,
      }),
    );
    expect(
      await screen.findByText(/Your discount covers this billing period. After that, you pay \$5 a month./u),
    ).toBeTruthy();
    expect(screen.getByLabelText("Saved credit card").textContent).toBe("**** 4242");
  });

  it("discloses a paid plan after a free renewal with an ownership discount", async () => {
    renderManage(
      pageProps({
        subscription: subscription({
          alive: false,
          price: 0,
          next_charge_price: 0,
          remaining_discount: { payments: null, regular_price: 500 },
        }),
      }),
    );
    expect(
      await screen.findByText(/Your next renewal is free. If your discount changes, you may pay up to \$5 a month./u),
    ).toBeTruthy();
  });

  it("names the last discounted payment", async () => {
    renderManage(
      pageProps({
        subscription: subscription({
          alive: false,
          next_charge_price: 400,
          remaining_discount: { payments: 1, regular_price: 500 },
        }),
      }),
    );
    expect(await screen.findByText(/Your next payment is \$4.*Your discount ends after that payment./u)).toBeTruthy();
  });

  it("shows the full amount before the member confirms an overdue restart", async () => {
    renderManage(pageProps({ subscription: subscription({ alive: false, is_overdue_for_charge: true }) }));
    expect(await screen.findByText(/charged .*5.* today/u)).toBeTruthy();
    expect(screen.getByRole("button", { name: "Restart membership" })).toBeTruthy();
  });

  it.each([
    ["added to the price", { subtotal: 500, tax_cents: 100 }, "US$6", "US$1"],
    ["inside the price", { subtotal: 500, tax_included_cents: 83 }, "US$5", "US$0.83"],
  ])("names the tax in today's charge when it is %s", async (_case, amounts, total, tax) => {
    vi.mocked(getSurcharges).mockResolvedValueOnce({
      vat_id_valid: false,
      has_vat_id_input: false,
      shipping_rate_cents: 0,
      tax_cents: 0,
      tax_included_cents: 0,
      buyer_currency_quote: null,
      ...amounts,
    });
    renderManage(
      pageProps({
        subscription: subscription({ alive: false, is_overdue_for_charge: true }),
        contact_info: { ...pageProps().contact_info, country: "DE" },
        countries: { DE: "Germany", US: "United States" },
      }),
    );

    expect(
      await screen.findByText(`You'll be charged ${total} today, including ${tax} for VAT in Germany.`),
    ).toBeTruthy();
  });

  it("opens on the saved PayPal account, labelled with its payer email", () => {
    renderManage(pageProps());

    expect(screen.getByRole("radio", { name: "PayPal · paypal-buyer@example.com" })).toHaveProperty("checked", true);
    expect(screen.getByRole("radio", { name: "Card" })).toHaveProperty("checked", false);
    expect(screen.queryByText(/Your saved payment method is PayPal/u)).toBeNull();
  });

  it("labels the saved PayPal account without an email when none is on file", () => {
    renderManage(pageProps({ used_paypal: { visual: "", usable: true } }));

    expect(screen.getByRole("radio", { name: "PayPal · saved account" })).toHaveProperty("checked", true);
  });

  it("keeps the saved PayPal account when the buyer updates without choosing another method", async () => {
    mocks.updateSubscription.mockResolvedValue({
      type: "done",
      message: "Your membership has been updated.",
      next: null,
    });
    renderManage(pageProps());

    await submitUpdate();

    await waitFor(() =>
      expect(mocks.updateSubscription).toHaveBeenCalledWith(expect.objectContaining({ cardParams: null })),
    );
  });

  it.each([
    ["cancelled", { alive: false }],
    ["pending cancellation", { alive: false, pending_cancellation: true }],
    ["fully charged", { remaining_charges_count: 0 }],
  ])("shows the same saved PayPal label for a %s membership", (_state, overrides) => {
    renderManage(pageProps({ subscription: subscription(overrides) }));

    expect(screen.getByRole("radio", { name: "PayPal · paypal-buyer@example.com" })).toHaveProperty("checked", true);
  });

  it("says why a card was refused in a toast and at the card, until the next try", async () => {
    mocks.updateSubscription.mockResolvedValue({
      type: "error",
      message: "Your card was declined.",
      cardRefused: true,
    });
    renderManage(pageProps({ used_paypal: null, used_card: savedCard }));
    await submitUpdate();

    await waitFor(() => expect(screen.getByLabelText("Card error").textContent).toBe("Your card was declined."));
    expect(showAlert).toHaveBeenCalledExactlyOnceWith("Your card was declined.", "error", { html: true });

    mocks.updateSubscription.mockResolvedValue({ type: "error", message: "Sorry, something went wrong." });
    await submitUpdate();
    await waitFor(() => expect(showAlert).toHaveBeenCalledTimes(2));
    expect(screen.getByLabelText("Card error").textContent).toBe("");
  });

  it("leaves the card fields unmarked when another payment method was refused", async () => {
    mocks.updateSubscription.mockResolvedValue({
      type: "error",
      message: "Your card was declined.",
      cardRefused: true,
    });
    renderManage(pageProps());
    await submitUpdate();
    await waitFor(() =>
      expect(showAlert).toHaveBeenCalledExactlyOnceWith("Your card was declined.", "error", { html: true }),
    );

    fireEvent.click(screen.getByRole("radio", { name: "Card" }));
    expect((await screen.findByLabelText("Card error")).textContent).toBe("");
  });

  it("names a PayPal account the seller can no longer charge and opens on the card fields instead", async () => {
    renderManage(pageProps({ used_paypal: { visual: "paypal-buyer@example.com", usable: false } }));

    expect(unavailableWarning()?.textContent).toBe(
      "Your saved payment method is PayPal (paypal-buyer@example.com). It can't be used for this membership anymore, so choose a new payment method below.",
    );
    expect(savedPayPalRadio()).toBeNull();
    expect(await screen.findByRole("radio", { name: "Card" })).toHaveProperty("checked", true);
  });

  it("offers the payment method fields while this period is free but the renewal is paid", () => {
    const free = { ...pageProps().subscription, price: 0, pre_discount_price: 500 };
    renderManage(pageProps({ subscription: free, used_card: savedCard, used_paypal: null }));
    expect(screen.queryByLabelText("Saved credit card")).toBeNull();
    cleanup();

    renderManage(
      pageProps({ subscription: { ...free, next_charge_price: 500 }, used_card: savedCard, used_paypal: null }),
    );
    expect(screen.getByLabelText("Saved credit card").textContent).toBe("**** 4242");
  });

  it("shows no saved PayPal for a card or for no saved payment method", () => {
    renderManage(pageProps({ used_paypal: null, used_card: savedCard }));
    expect(savedPayPalRadio()).toBeNull();
    expect(screen.getByLabelText("Saved credit card").textContent).toBe("**** 4242");
    cleanup();

    renderManage(pageProps({ used_paypal: null }));
    expect(savedPayPalRadio()).toBeNull();
    expect(screen.queryByText(giftWarning)).toBeNull();
  });

  it("shows the card the membership renews on after switching from the saved PayPal account", async () => {
    renderManage(pageProps());
    mocks.updateSubscription.mockImplementation(() => {
      inertia.serverProps = pageProps({ used_card: savedCard, used_paypal: null });
      return Promise.resolve({ type: "done", message: "Your membership has been updated.", next: null });
    });

    fireEvent.click(screen.getByRole("radio", { name: "Card" }));
    await submitUpdate();

    await waitFor(() => expect(screen.getByLabelText("Saved credit card").textContent).toBe("**** 4242"));
    expect(mocks.updateSubscription).toHaveBeenCalledWith(
      expect.objectContaining({ cardParams: mocks.newCard.cardParamsResult.cardParams }),
    );
    // The saved PayPal account is gone, so the radio rows only appear once the PayPal SDK has
    // decided whether PayPal is still available (usePayPalImplementation loads it in an effect).
    // Asserting synchronously here races that load.
    expect(await screen.findByRole("radio", { name: "Card" })).toHaveProperty("checked", true);
    expect(savedPayPalRadio()).toBeNull();
  });

  describe("for a gift", () => {
    it("does not ask the recipient to add a payment method when their own PayPal account is saved", () => {
      renderManage(pageProps({ subscription: giftSubscription }));

      expect(savedPayPalRadio()).not.toBeNull();
      expect(screen.queryByText(giftWarning)).toBeNull();
    });

    it("still asks for a payment method when the saved PayPal account can't be charged", () => {
      renderManage(
        pageProps({
          subscription: giftSubscription,
          used_paypal: { visual: "paypal-buyer@example.com", usable: false },
        }),
      );

      expect(screen.getByText(giftWarning)).toBeTruthy();
    });

    it("asks for a payment method when none is saved and not when a card is", () => {
      renderManage(pageProps({ subscription: giftSubscription, used_paypal: null }));
      expect(screen.getByText(giftWarning)).toBeTruthy();
      cleanup();

      renderManage(pageProps({ subscription: giftSubscription, used_paypal: null, used_card: savedCard }));
      expect(screen.queryByText(giftWarning)).toBeNull();
    });

    it("drops the warning once the recipient's update saves a card", async () => {
      renderManage(pageProps({ subscription: giftSubscription, used_paypal: null }));
      expect(screen.getByText(giftWarning)).toBeTruthy();
      mocks.updateSubscription.mockImplementation(() => {
        inertia.serverProps = pageProps({ subscription: giftSubscription, used_paypal: null, used_card: savedCard });
        return Promise.resolve({ type: "done", message: "Your membership has been updated.", next: null });
      });

      await submitUpdate();

      await waitFor(() => expect(inertia.visit).toHaveBeenCalled());
      await waitFor(() => expect(screen.queryByText(giftWarning)).toBeNull());
    });

    it("selects the saved PayPal account and drops the warning once the reload brings it in", () => {
      renderManage(pageProps({ subscription: giftSubscription, used_paypal: null }));
      expect(screen.getByText(giftWarning)).toBeTruthy();

      // What Manage's post-update reload delivers after a PayPal approval.
      inertia.serverProps = pageProps({ subscription: giftSubscription });
      act(() => inertia.visit(window.location.href));

      expect(screen.getByRole("radio", { name: "PayPal · paypal-buyer@example.com" })).toHaveProperty("checked", true);
      expect(screen.queryByText(giftWarning)).toBeNull();
    });
  });
});

describe("SubscriptionsManage opened from the seller's own site", () => {
  afterEach(cleanup);

  it("proves itself with the session in every request, because it has no cookie", async () => {
    mocks.updateSubscription.mockResolvedValue({ type: "done", message: "Updated", next: null });
    renderManage(pageProps({ manage_session: "signed", used_paypal: null }));

    await submitUpdate();
    const session: unknown = expect.objectContaining({ manage_session: "signed" });
    await waitFor(() => expect(mocks.updateSubscription).toHaveBeenLastCalledWith(session));
    expect(vi.mocked(getReusablePaymentMethodResult).mock.lastCall?.[1].products).toEqual([session]);

    fireEvent.click(screen.getByRole("button", { name: "Cancel membership" }));
    expect(inertia.post).toHaveBeenCalledWith({ manage_session: "signed" });
  });

  it("keeps the session in its address, so the page opens again after a change", async () => {
    mocks.updateSubscription.mockResolvedValue({ type: "done", message: "Updated", next: null });
    window.history.replaceState(null, "", "/manage?manage_session=signed&declined=true");
    renderManage(pageProps({ manage_session: "signed", used_paypal: null }));

    await submitUpdate();
    await waitFor(() =>
      expect(vi.mocked(inertia.visit).mock.lastCall?.[0]).toMatch(/\/manage\?manage_session=signed$/u),
    );
  });
});

describe("SubscriptionsManage when a member is about to cancel", () => {
  beforeEach(() => {
    vi.mocked(inertia.post).mockClear();
    vi.mocked(showAlert).mockClear();
  });
  afterEach(cleanup);

  const member = (overrides: Record<string, unknown> = {}) =>
    pageProps({ subscription: subscription({ end_time_of_subscription: "2099-01-30T12:00:00Z", ...overrides }) });
  const offered = { cancellation_offer: { plan_revision: "first", price: 400, regular_price: 500, payments: 3 } };
  const press = (name: string, place: Pick<typeof screen, "getByRole"> = screen) =>
    fireEvent.click(place.getByRole("button", { name }));
  const question = () => screen.getByRole("dialog", { name: "Keep your membership for $4 a month?" });

  it("cancels at once where the seller offers nothing", () => {
    renderManage(member());
    press("Cancel membership");

    expect(screen.queryByRole("dialog")).toBeNull();
    expect(inertia.post).toHaveBeenCalledExactlyOnceWith({ manage_session: null });
  });

  it("shows the seller's lower price first, and sends nothing until the member chooses", () => {
    renderManage(member(offered));
    press("Cancel membership");

    expect(question().textContent).toContain(
      "If you stay, your next 3 payments, from Jan 30, 2099, are $4 instead of $5. After that, you pay $5 a month again.If you cancel, you keep your membership until Jan 30, 2099 and pay nothing more.",
    );
    press("Close");
    expect(screen.queryByRole("dialog")).toBeNull();
    expect(inertia.post).not.toHaveBeenCalled();
  });

  it("takes the price that the member saw, and says what the next payment is", () => {
    renderManage(member(offered));
    press("Cancel membership");
    inertia.serverProps = {
      ...member({ price: 400, next_charge_price: 400, remaining_discount: { payments: 3, regular_price: 500 } }),
      offer_accepted: true,
    };
    press("Keep it for $4 a month");

    expect(inertia.post).toHaveBeenCalledExactlyOnceWith({
      manage_session: null,
      price_cents: 400,
      payments: 3,
      plan_revision: "first",
    });
    expect(showAlert).toHaveBeenCalledExactlyOnceWith("Saved. Your next payment, on Jan 30, 2099, is $4.", "success");
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("does not report success when a different plan costs the old offer price", () => {
    renderManage(member(offered));
    press("Cancel membership");
    inertia.serverProps = member({ price: 400, next_charge_price: 400 });
    press("Keep it for $4 a month");
    expect(showAlert).not.toHaveBeenCalled();
  });

  // The layout says why.
  it("keeps the question open with the offer as it is now when the server refuses what the member saw", () => {
    renderManage(member(offered));
    press("Cancel membership");
    inertia.serverProps = member({
      cancellation_offer: { plan_revision: "changed", price: 450, regular_price: 500, payments: 2 },
    });
    press("Keep it for $4 a month");

    expect(screen.getByRole("dialog", { name: "Keep your membership for $4.50 a month?" }).textContent).toContain(
      "If you stay, your next 2 payments, from Jan 30, 2099, are $4.50 instead of $5.",
    );

    inertia.serverProps = member();
    press("Keep it for $4.50 a month");
    expect(inertia.post).toHaveBeenLastCalledWith({
      manage_session: null,
      price_cents: 450,
      payments: 2,
      plan_revision: "changed",
    });
    expect(screen.queryByRole("dialog")).toBeNull();
    expect(showAlert).not.toHaveBeenCalled();
  });

  it("cancels for a member who does not want the offer", () => {
    renderManage(member(offered));
    press("Cancel membership");
    press("Cancel membership", within(question()));

    expect(inertia.post).toHaveBeenCalledExactlyOnceWith({ manage_session: null });
    expect(showAlert).not.toHaveBeenCalled();
  });
});

describe("SubscriptionsManage current plan status", () => {
  afterEach(cleanup);

  const tieredProps = (overrides: Record<string, unknown>) =>
    pageProps({
      product: {
        ...pageProps().product,
        is_tiered_membership: true,
        options: [
          {
            id: "option-1",
            name: "Tier",
            quantity_left: null,
            description: null,
            price_difference_cents: null,
            recurrence_price_values: { monthly: { price_cents: 500, suggested_price_cents: null } },
            is_pwyw: false,
            duration_in_minutes: null,
          },
        ],
      },
      subscription: subscription({ option_id: "option-1", ...overrides }),
    });

  it("states the next charge instead of promising that a free current price will remain", () => {
    renderManage(tieredProps({ price: 0, pre_discount_price: 0, next_charge_price: 500 }));
    expect(screen.queryByText(/based on previous pricing\. Your next charge will be \$5\./u)).not.toBeNull();
    expect(screen.queryByText(/will remain the same/u)).toBeNull();
  });

  it.each([
    [1, "1 more payment"],
    [3, "3 more payments"],
  ])("says what a discount that ends leaves to pay, with %i to go", (payments, left) => {
    const regular = { pre_discount_price: 500, remaining_discount: { payments, regular_price: 500 } };
    renderManage(tieredProps({ price: 400, ...regular }));

    expect(screen.queryByText(`You pay $4 a month for ${left}. After that, it's $5 a month.`)).not.toBeNull();
    expect(screen.queryByText(/based on previous pricing/u)).toBeNull();
  });

  it("says once for a membership that charges a single time, in the price and in the current plan", () => {
    renderManage(
      tieredProps({ price: 300, pre_discount_price: 300, remaining_charges_count: 0, is_single_charge: true }),
    );
    expect(screen.queryByText(/Your current plan is \$3 once, based on previous pricing\./u)).not.toBeNull();
    expect(document.body.textContent).toContain("$10 once");
    expect(document.body.textContent).not.toContain("a month");
  });

  it("keeps the previous-pricing promise when the next charge stays at the current price", () => {
    renderManage(tieredProps({ price: 300, pre_discount_price: 300, next_charge_price: 300 }));
    expect(
      screen.queryByText(
        /based on previous pricing\. This price will remain the same when updating your payment method\./u,
      ),
    ).not.toBeNull();
  });
});

describe("SubscriptionsManage pay-what-you-want hint", () => {
  afterEach(cleanup);

  const pwywProps = (discount: Record<string, unknown>) =>
    pageProps({
      product: {
        ...pageProps().product,
        is_tiered_membership: true,
        price_cents: 0,
        recurrences: [{ id: "price-monthly", recurrence: "monthly", price_cents: 2400 }],
        options: [
          {
            id: "option-1",
            name: "Tier",
            quantity_left: null,
            description: null,
            price_difference_cents: null,
            recurrence_price_values: { monthly: { price_cents: 2400, suggested_price_cents: 2400 } },
            is_pwyw: true,
            duration_in_minutes: null,
          },
        ],
      },
      subscription: subscription({
        option_id: "option-1",
        price: 1680,
        pre_discount_price: 2400,
        discount,
        option_discounts: { "option-1": discount },
      }),
    });

  it("offers the payment method fields to an unchanged pay-what-you-want plan that is free now but paid at renewal", () => {
    const props = pwywProps({
      type: "percent",
      percents: 100,
      product_ids: null,
      expires_at: null,
      minimum_quantity: null,
      duration_in_billing_cycles: null,
      minimum_amount_cents: null,
    });
    renderManage({
      ...props,
      subscription: { ...props.subscription, price: 0, next_charge_price: 2400 },
      used_card: savedCard,
      used_paypal: null,
    });
    expect(screen.getByLabelText("Saved credit card").textContent).toBe("**** 4242");
  });

  it("compares the entered price to the original payment after a discount ends", async () => {
    const props = pwywProps({});
    renderManage({
      ...props,
      subscription: {
        ...props.subscription,
        alive: false,
        original_price: 0,
        price: 2400,
        discount: null,
        option_discounts: {},
      },
    });
    expect(await screen.findByText("You'll be charged US$24 today.")).toBeTruthy();
  });

  const pwywInput = () => {
    const inputs = screen
      .getAllByLabelText("Name a fair price:")
      .filter((element): element is HTMLInputElement => element instanceof HTMLInputElement);
    const input = inputs.at(0);
    if (inputs.length !== 1 || !input) throw new Error(`expected one amount input, found ${inputs.length}`);
    return input;
  };

  it("hints the amount after a percent code, which is what the subscriber pays", () => {
    renderManage(
      pwywProps({
        type: "percent",
        percents: 30,
        product_ids: null,
        expires_at: null,
        minimum_quantity: null,
        duration_in_billing_cycles: null,
        minimum_amount_cents: null,
      }),
    );

    expect(pwywInput().getAttribute("placeholder")).toBe("16.80+");
  });

  it("hints the full amount for a once-per-cart amount, which the cart subtracts", () => {
    renderManage(
      pwywProps({
        type: "fixed",
        cents: 720,
        once_per_cart: true,
        once_per_cart_amount_cents: 720,
        product_ids: null,
        expires_at: null,
        minimum_quantity: null,
        duration_in_billing_cycles: null,
        minimum_amount_cents: null,
      }),
    );

    expect(pwywInput().getAttribute("placeholder")).toBe("24+");
  });

  it("drops the code from the hint when fewer seats no longer meet its minimum", () => {
    const discount = {
      type: "percent",
      percents: 30,
      product_ids: null,
      expires_at: null,
      minimum_quantity: 2,
      duration_in_billing_cycles: null,
      minimum_amount_cents: null,
    };
    const props = pwywProps(discount);
    renderManage({
      ...props,
      product: {
        ...props.product,
        is_multiseat_license: true,
        recurrences: [{ id: "price-monthly", recurrence: "monthly", price_cents: 1000 }],
        options: [
          {
            id: "option-1",
            name: "Tier",
            quantity_left: null,
            description: null,
            price_difference_cents: null,
            recurrence_price_values: { monthly: { price_cents: 1000, suggested_price_cents: 2400 } },
            is_pwyw: true,
            duration_in_minutes: null,
          },
        ],
      },
      subscription: { ...props.subscription, quantity: 2 },
    });
    expect(pwywInput().getAttribute("placeholder")).toBe("16.80+");

    fireEvent.change(screen.getByLabelText("Seats"), { target: { value: "1" } });

    expect(pwywInput().getAttribute("placeholder")).toBe("24+");
  });
});

describe("SubscriptionsManage selected plan for a new card's future charges", () => {
  beforeEach(() => {
    mocks.updateSubscription.mockReset();
    mocks.updateSubscription.mockResolvedValue({
      type: "done",
      message: "Your membership has been updated.",
      next: null,
    });
    vi.mocked(getReusablePaymentMethodResult).mockClear();
  });
  afterEach(cleanup);

  const tier = (id: string, name: string, monthly: number, yearly: number) => ({
    id,
    name,
    quantity_left: null,
    description: null,
    price_difference_cents: null,
    recurrence_price_values: {
      monthly: { price_cents: monthly, suggested_price_cents: null },
      yearly: { price_cents: yearly, suggested_price_cents: null },
    },
    is_pwyw: false,
    duration_in_minutes: null,
  });

  const tieredProps = (gold: { monthly: number; yearly: number }) =>
    pageProps({
      product: {
        ...pageProps().product,
        is_tiered_membership: true,
        price_cents: 0,
        recurrences: [
          { id: "price-monthly", recurrence: "monthly", price_cents: 0 },
          { id: "price-yearly", recurrence: "yearly", price_cents: 0 },
        ],
        options: [
          tier("tier-silver", "Silver", 500, 5000),
          tier("tier-gold", "Gold", gold.monthly, gold.yearly),
          tier("tier-bronze", "Bronze", gold.monthly, gold.yearly),
        ],
      },
      subscription: subscription({ option_id: "tier-silver" }),
      used_paypal: null,
    });

  const preparedPlan = () => {
    const call = vi.mocked(getReusablePaymentMethodResult).mock.lastCall;
    return call?.[1].products[0]?.subscriptionPlan;
  };

  it.each([
    {
      scenario: "a discounted upgrade",
      monthly: 1000,
      credit: 300,
      due: 500,
      plan: 800,
      message: "You'll be charged US$5 today.",
    },
    {
      scenario: "an upgrade during the remaining trial",
      monthly: 1000,
      credit: 0,
      due: 0,
      plan: 800,
      message: "You won't pay anything today. Your next payment is $8. We bill you monthly.",
      inTrial: true,
    },
    {
      scenario: "a downgrade with time left",
      monthly: 400,
      credit: 100,
      due: 0,
      plan: 320,
      message: "You won't pay anything today. Your next payment is $3.20. We bill you monthly.",
    },
    {
      scenario: "credit that covers the price of a different tier",
      monthly: 625,
      credit: 500,
      due: 99,
      plan: 500,
      message: "You'll be charged US$0.99 today.",
    },
    {
      scenario: "an overdue restart with a discount on a retained version",
      monthly: 1300,
      credit: 300,
      due: 1040,
      plan: 1040,
      message: "You'll be charged US$10.40 today.",
      overdue: true,
    },
  ])("submits the price shown for $scenario", async ({ monthly, credit, due, plan, message, inTrial, overdue }) => {
    const discount = {
      type: "percent",
      percents: 20,
      minimum_quantity: null,
      minimum_amount_cents: null,
      product_ids: null,
    };
    renderManage({
      ...tieredProps({ monthly, yearly: 9000 }),
      subscription: subscription({
        option_id: "tier-silver",
        alive: false,
        is_in_free_trial: !!inTrial,
        is_overdue_for_charge: !!overdue,
        prorated_discount_price_cents: credit,
        discount: overdue ? { ...discount, option_ids_by_product: { "product-id": ["retained"] } } : discount,
        option_discounts: { "tier-gold": discount },
      }),
    });

    fireEvent.click(screen.getByRole("radio", { name: "Gold" }));
    expect(await screen.findByText(message)).toBeTruthy();
    const button = screen.getByRole("button", { name: "Restart membership" });
    await waitFor(() => expect(button).toHaveProperty("disabled", false));
    fireEvent.click(button);

    await waitFor(() =>
      expect(mocks.updateSubscription).toHaveBeenCalledWith(
        expect.objectContaining({
          variants: ["tier-gold"],
          perceived_price_cents: plan,
          perceived_upgrade_price_cents: due,
        }),
      ),
    );
  });

  it("submits zero when an installment restarts before the next payment is due", async () => {
    renderManage(
      pageProps({
        subscription: subscription({ alive: false, is_installment_plan: true, remaining_charges_count: 2 }),
        used_paypal: null,
        used_card: savedCard,
      }),
    );
    const button = screen.getByRole("button", { name: "Restart installment plan" });
    await waitFor(() => expect(button).toHaveProperty("disabled", false));
    expect(screen.queryByText(/charged .* today/u)).toBeNull();
    fireEvent.click(button);
    await waitFor(() =>
      expect(mocks.updateSubscription).toHaveBeenCalledWith(
        expect.objectContaining({ perceived_upgrade_price_cents: 0 }),
      ),
    );
  });

  it.each([
    { quantity: 1, price: 500, renewal: "$5" },
    { quantity: 2, price: 1001, renewal: "$10.01" },
  ])(
    "keeps the trial renewal price after returning to the original tier with $quantity seats",
    async ({ quantity, price, renewal }) => {
      const discount = { type: "percent", percents: 50, minimum_quantity: null, minimum_amount_cents: null };
      renderManage({
        ...tieredProps({ monthly: 900, yearly: 9000 }),
        subscription: subscription({
          option_id: "tier-silver",
          alive: false,
          is_in_free_trial: true,
          keeps_trial_price: true,
          quantity,
          price,
          original_price: price,
          next_charge_price: price,
          discount,
          option_discounts: { "tier-silver": discount, "tier-gold": discount },
        }),
      });

      expect(screen.getByRole("radio", { name: "Silver" }).textContent).not.toContain("$2.50");
      expect(screen.getByRole("radio", { name: "Gold" }).textContent).toContain("$4.50");
      fireEvent.click(screen.getByRole("radio", { name: "Gold" }));
      fireEvent.click(screen.getByRole("radio", { name: "Silver" }));
      expect((await screen.findByText(/Your next payment is/u)).textContent).toContain(
        `Your next payment is ${renewal} on`,
      );
      expect(screen.queryByText(/Restarting will update/u)).toBeNull();
      const restart = await screen.findByRole("button", { name: "Restart membership" });
      await waitFor(() => expect(restart).toHaveProperty("disabled", false));
      fireEvent.click(restart);
      await waitFor(() => expect(mocks.updateSubscription).toHaveBeenCalledTimes(1));
      expect(mocks.updateSubscription).toHaveBeenCalledWith(expect.objectContaining({ perceived_price_cents: price }));
    },
  );

  it("prepares the card with the tier and billing period the buyer picked", async () => {
    renderManage(tieredProps({ monthly: 900, yearly: 9000 }));

    fireEvent.click(screen.getByRole("radio", { name: "Gold" }));
    fireEvent.change(screen.getByLabelText("Recurrence"), { target: { value: "yearly" } });
    await submitUpdate();

    await waitFor(() => expect(mocks.updateSubscription).toHaveBeenCalledTimes(1));
    expect(getReusablePaymentMethodResult).toHaveBeenCalledTimes(1);
    expect(preparedPlan()).toEqual({
      variants: ["tier-gold"],
      price_id: "price-yearly",
      quantity: 1,
      price_range: undefined,
      perceived_price_cents: 9000,
    });
    expect(mocks.updateSubscription).toHaveBeenCalledWith(expect.objectContaining(preparedPlan()));
  });

  it("prepares the card with the last tier picked when it costs the same as the one picked before", async () => {
    renderManage(tieredProps({ monthly: 900, yearly: 9000 }));

    fireEvent.click(screen.getByRole("radio", { name: "Gold" }));
    fireEvent.click(screen.getByRole("radio", { name: "Bronze" }));
    await submitUpdate();

    await waitFor(() => expect(mocks.updateSubscription).toHaveBeenCalledTimes(1));
    expect(getReusablePaymentMethodResult).toHaveBeenCalledTimes(1);
    expect(preparedPlan()).toEqual({
      variants: ["tier-bronze"],
      price_id: "price-monthly",
      quantity: 1,
      price_range: undefined,
      perceived_price_cents: 900,
    });
    expect(mocks.updateSubscription).toHaveBeenCalledWith(expect.objectContaining(preparedPlan()));
  });
});

describe("SubscriptionsManage with a change that waits for the next renewal", () => {
  beforeEach(() => {
    mocks.updateSubscription.mockReset();
    mocks.updateSubscription.mockResolvedValue({
      type: "done",
      message: "Your membership has been updated.",
      next: null,
    });
    window.history.replaceState(null, "", "/manage");
  });
  afterEach(cleanup);

  const tier = (id: string, name: string, monthly: number, isPWYW = false) => ({
    id,
    name,
    quantity_left: null,
    description: null,
    price_difference_cents: null,
    recurrence_price_values: {
      monthly: { price_cents: monthly, suggested_price_cents: null },
      yearly: { price_cents: monthly * 10, suggested_price_cents: null },
    },
    is_pwyw: isPWYW,
    duration_in_minutes: null,
  });
  const starter = tier("starter", "Starter", 500);
  const starterLater = { option_id: "starter", name: "Starter", recurrence: "monthly", quantity: 1, price: 500 };

  // The buyer has Crew, and chose Starter for the next renewal.
  const waiting = ({
    change = starterLater,
    product = {},
    ...overrides
  }: { change?: object | null; product?: object } & Record<string, unknown> = {}) =>
    pageProps({
      product: {
        ...pageProps().product,
        is_tiered_membership: true,
        price_cents: 0,
        recurrences: [
          { id: "price-monthly", recurrence: "monthly", price_cents: 0 },
          { id: "price-yearly", recurrence: "yearly", price_cents: 0 },
        ],
        options: [starter, tier("crew", "Crew", 1200)],
        ...product,
      },
      subscription: subscription({
        option_id: "crew",
        price: 1200,
        original_price: 1200,
        pre_discount_price: 1200,
        end_time_of_subscription: "2099-01-30T12:00:00Z",
        ...overrides,
      }),
      used_paypal: null,
      used_card: savedCard,
      scheduled_change: change,
    });
  const notice = () => screen.queryByText(/membership changes to/u)?.textContent;
  const chosenTier = () => screen.getByRole("radio", { checked: true }).getAttribute("aria-label");
  const amount = () => screen.getByLabelText("Name a fair price:");
  const fill = (field: HTMLElement, value: string) => fireEvent.change(field, { target: { value } });
  const submitted = async (label = "Update membership") => {
    const button = await screen.findByRole("button", { name: label });
    await waitFor(() => expect(button).toHaveProperty("disabled", false));
    fireEvent.click(button);
    await waitFor(() => expect(mocks.updateSubscription).toHaveBeenCalledTimes(1));
    const request: unknown = mocks.updateSubscription.mock.lastCall?.[0];
    return request;
  };

  it("opens on what waits, says so, and leaves it alone when the buyer only saves a card", async () => {
    renderManage(waiting());
    expect(notice()).toBe("Your membership changes to Starter on Jan 30, 2099. To keep what you have, choose Crew.");
    expect(chosenTier()).toBe("Starter");

    const request = await submitted();
    expect(request).toMatchObject({
      variants: ["crew"],
      perceived_price_cents: 1200,
      perceived_upgrade_price_cents: 0,
    });
    expect(request).not.toHaveProperty("keep_current_plan");
  });

  const review = () => screen.queryByText(/^This isn't done yet\./u)?.textContent;
  const openFromEmail = (query: string) => window.history.replaceState(null, "", `/manage?token=mailed&${query}`);
  const onStarter = {
    change: null,
    option_id: "starter",
    price: 500,
    original_price: 500,
    pre_discount_price: 500,
  };

  it("asks nothing by email while the member keeps the plan and the change that waits is no longer sold", () => {
    renderManage({ ...waiting({ product: { options: [tier("crew", "Crew", 1200)] } }), manage_session: "signed" });
    expect(chosenTier()).toBe("Crew");
    expect(screen.getByRole("button", { name: "Update membership" })).toBeTruthy();
    expect(screen.queryByText(/if you confirm today|We make this change only if you confirm/u)).toBeNull();
    expect(screen.getByLabelText("Saved credit card")).toBeTruthy();
  });

  it("asks the member by email before a page from the seller's site makes them pay more", async () => {
    mocks.updateSubscription.mockResolvedValue({ type: "confirmation_sent", message: "We emailed a link." });
    vi.mocked(showAlert).mockClear();
    vi.mocked(inertia.visit).mockClear();
    renderManage({ ...waiting(onStarter), manage_session: "signed" });
    expect(screen.getByLabelText("Saved credit card")).toBeTruthy();
    expect(screen.getByLabelText("Email address")).toHaveProperty("disabled", true);

    fireEvent.click(screen.getByRole("radio", { name: "Crew" }));
    expect(
      await screen.findByText(
        /^(You'll be charged US\$[\d.]+ if you confirm today|We make this change only if you confirm)\.$/u,
      ),
    ).toBeTruthy();
    expect(screen.queryByLabelText("Saved credit card")).toBeNull();

    expect(await submitted("Email me a link to confirm")).toMatchObject({
      variants: ["crew"],
      manage_session: "signed",
      perceived_price_cents: 1200,
    });
    await waitFor(() => expect(showAlert).toHaveBeenCalledWith("We emailed a link.", "success"));
    expect(inertia.visit).not.toHaveBeenCalled();
  });

  it("says what the member keeps when they ask to take back a cheaper plan", async () => {
    renderManage({ ...waiting(), manage_session: "signed" });
    fireEvent.click(screen.getByRole("radio", { name: "Crew" }));
    expect(await screen.findByText("You keep your current plan only if you confirm.")).toBeTruthy();
    expect(screen.getByRole("button", { name: "Email me a link to confirm" })).toBeTruthy();
  });

  it("does not ask before a cheaper plan", async () => {
    renderManage({ ...waiting({ change: null }), manage_session: "signed" });
    fireEvent.click(screen.getByRole("radio", { name: "Starter" }));
    expect(await submitted()).toMatchObject({ variants: ["starter"], perceived_price_cents: 500 });
  });

  // $3 off each seat, for two more payments.
  const discount = {
    type: "fixed",
    cents: 300,
    product_ids: null,
    expires_at: null,
    minimum_quantity: null,
    duration_in_billing_cycles: null,
    minimum_amount_cents: null,
  };
  const discounted = (overrides: Record<string, unknown> = {}) => ({
    ...waiting({
      product: { is_multiseat_license: true },
      change: null,
      price: 900,
      discount,
      option_discounts: { starter: discount, crew: discount },
      remaining_discount: { payments: 2, regular_price: 1200 },
      ...overrides,
    }),
    manage_session: "signed",
  });

  it("asks the member before a plan that costs less only until their discount ends", async () => {
    renderManage(discounted());
    fireEvent.click(screen.getByRole("radio", { name: "Starter" }));
    fill(screen.getByLabelText("Seats"), "3");
    // $6 a month in place of $9, and $15 in place of $12 once the discount has ended.
    expect(await submitted("Email me a link to confirm")).toMatchObject({
      variants: ["starter"],
      quantity: 3,
      perceived_price_cents: 600,
    });
  });

  it("does not ask before a plan that also costs less after the discount", async () => {
    renderManage(discounted());
    fireEvent.click(screen.getByRole("radio", { name: "Starter" }));
    fill(screen.getByLabelText("Seats"), "2");
    expect(await submitted()).toMatchObject({ variants: ["starter"], quantity: 2, perceived_price_cents: 400 });
  });

  it.each([
    { seats: "4", costs: "$8 a month, then $20", label: "Email me a link to confirm" },
    { seats: "2", costs: "$4 a month, then $10", label: "Update membership" },
  ])("compares $costs with the change that waits", ({ seats, label }) => {
    // $9 a month, then $12.
    const change = { option_id: "crew", name: "Crew", recurrence: "monthly", quantity: 1, price: 900 };
    renderManage(
      discounted({ change, quantity: 2, price: 1800, remaining_discount: { payments: 2, regular_price: 2400 } }),
    );
    fireEvent.click(screen.getByRole("radio", { name: "Starter" }));
    fill(screen.getByLabelText("Seats"), seats);
    expect(screen.getByRole("button", { name: label })).toBeTruthy();
  });

  it("says that the server asked where only the server knows that a discount gets smaller", async () => {
    mocks.updateSubscription.mockResolvedValue({ type: "confirmation_sent", message: "We emailed a link." });
    vi.mocked(showAlert).mockClear();
    vi.mocked(inertia.visit).mockClear();
    const free = { ...discount, type: "percent", percents: 100, tiered: true };
    renderManage(
      discounted({
        price: 0,
        original_price: 0,
        discount: free,
        option_discounts: { starter: free, crew: free },
        remaining_discount: null,
      }),
    );
    fill(screen.getByLabelText("Seats"), "2");
    expect(await submitted()).toMatchObject({ variants: ["crew"], quantity: 2, perceived_price_cents: 0 });
    await waitFor(() => expect(showAlert).toHaveBeenCalledWith("We emailed a link.", "success"));
    expect(inertia.visit).not.toHaveBeenCalled();
  });

  it("opens from the email on the change to confirm, and says so until the buyer chooses another", async () => {
    openFromEmail("option=crew&recurrence=yearly&quantity=1&price=12000");
    renderManage(waiting(onStarter));
    expect(chosenTier()).toBe("Crew");
    expect(review()).toBe('This isn\'t done yet. To confirm, press "Update membership".');

    fireEvent.click(screen.getByRole("radio", { name: "Starter" }));
    expect(review()).toBeUndefined();
    fireEvent.click(screen.getByRole("radio", { name: "Crew" }));
    expect(await submitted()).toMatchObject({ variants: ["crew"], perceived_price_cents: 12000 });
  });

  it("forgets the change from the email once the buyer saved another choice", async () => {
    mocks.updateSubscription.mockResolvedValue({ type: "done", message: "Saved.", next: null });
    vi.mocked(inertia.visit).mockClear();
    openFromEmail("option=crew&recurrence=monthly&quantity=1&price=1200");
    renderManage(waiting(onStarter));
    fireEvent.click(screen.getByRole("radio", { name: "Starter" }));
    await submitted();
    await waitFor(() => expect(inertia.visit).toHaveBeenCalledTimes(1));
    expect(vi.mocked(inertia.visit).mock.lastCall?.[0]).toMatch(/\/manage$/u);
  });

  it("opens from the email on the price that the buyer named for all seats", async () => {
    openFromEmail("option=crew&recurrence=monthly&quantity=2&price=3000");
    renderManage(
      waiting({
        ...onStarter,
        product: { is_multiseat_license: true, options: [starter, tier("crew", "Crew", 1200, true)] },
      }),
    );
    expect(amount()).toHaveProperty("value", "15");
    expect(await submitted()).toMatchObject({ variants: ["crew"], quantity: 2, perceived_price_cents: 3000 });
  });

  it("takes back a cheaper plan from the email", async () => {
    openFromEmail("option=crew&recurrence=monthly&quantity=1&price=1200");
    renderManage(waiting());
    expect(chosenTier()).toBe("Crew");
    expect(review()).toBeTruthy();
    expect(await submitted()).toMatchObject({ variants: ["crew"], keep_current_plan: true });
  });

  it.each([
    { about: "a tier that is gone", query: "option=gone&recurrence=monthly&quantity=1&price=1200", session: null },
    { about: "seats that are not sold", query: "option=crew&recurrence=monthly&quantity=3&price=3600", session: null },
    {
      about: "a page from the seller's site",
      query: "option=crew&recurrence=monthly&quantity=1&price=1200",
      session: "signed",
    },
  ])("leaves the plan alone when the address names $about", ({ query, session }) => {
    openFromEmail(query);
    renderManage({ ...waiting(onStarter), manage_session: session });
    expect(chosenTier()).toBe("Starter");
    expect(review()).toBeUndefined();
  });

  it.each([
    { price: 1200, about: "at its present price" },
    { price: 900, about: "at an older price that the buyer still has" },
  ])("takes the change back when the buyer chooses the tier they have $about", async ({ price }) => {
    renderManage(waiting({ price, original_price: price, pre_discount_price: price }));
    fireEvent.click(screen.getByRole("radio", { name: "Crew" }));

    expect(await submitted()).toMatchObject({
      variants: ["crew"],
      perceived_price_cents: price,
      perceived_upgrade_price_cents: 0,
      keep_current_plan: true,
    });
  });

  it("takes back fewer seats", async () => {
    renderManage(
      waiting({
        product: { is_multiseat_license: true, options: [tier("crew", "Crew", 400)] },
        change: { option_id: "crew", name: "Crew", recurrence: "monthly", quantity: 2, price: 800 },
        quantity: 3,
      }),
    );
    expect(notice()).toBe("Your membership changes to 2 seats on Jan 30, 2099. To keep 3 seats, choose 3.");
    expect(screen.getByLabelText("Seats")).toHaveProperty("value", "2");

    fill(screen.getByLabelText("Seats"), "3");
    expect(await submitted()).toMatchObject({ quantity: 3, perceived_price_cents: 1200, keep_current_plan: true });
  });

  it("brings back the price that the buyer named for each plan", async () => {
    renderManage(
      waiting({
        product: { options: [tier("starter", "Starter", 500, true), tier("crew", "Crew", 1200, true)] },
        change: { ...starterLater, price: 700 },
        price: 1500,
        original_price: 1500,
        pre_discount_price: 1500,
      }),
    );
    expect(amount()).toHaveProperty("value", "7");
    fireEvent.click(screen.getByRole("radio", { name: "Crew" }));
    expect(amount()).toHaveProperty("value", "15");
    fireEvent.click(screen.getByRole("radio", { name: "Starter" }));
    expect(amount()).toHaveProperty("value", "7");
    // A price that the buyer clears stays empty.
    fill(amount(), "");
    expect(amount()).toHaveProperty("value", "");
    fireEvent.click(screen.getByRole("radio", { name: "Crew" }));

    expect(await submitted()).toMatchObject({
      variants: ["crew"],
      price_range: 1500,
      perceived_price_cents: 1500,
      keep_current_plan: true,
    });
  });

  it("brings back the price that the buyer named for each number of seats", async () => {
    renderManage(
      waiting({
        product: { is_multiseat_license: true, options: [tier("crew", "Crew", 1200, true)] },
        change: { option_id: "crew", name: "Crew", recurrence: "monthly", quantity: 2, price: 4000 },
        price: 4500,
        original_price: 4500,
        pre_discount_price: 4500,
        quantity: 3,
      }),
    );
    const seats = screen.getByLabelText("Seats");
    expect(amount()).toHaveProperty("value", "20");
    fill(seats, "3");
    expect(amount()).toHaveProperty("value", "15");
    // The number of seats may pass others on its way.
    fill(seats, "1");
    fill(seats, "2");
    expect(amount()).toHaveProperty("value", "20");
    fill(seats, "1");
    fill(seats, "3");
    expect(amount()).toHaveProperty("value", "15");

    expect(await submitted()).toMatchObject({
      quantity: 3,
      price_range: 4500,
      perceived_price_cents: 4500,
      keep_current_plan: true,
    });
  });

  it("keeps the price that the buyer types while the seats change", async () => {
    renderManage(
      waiting({
        product: { is_multiseat_license: true, options: [tier("crew", "Crew", 1200, true)] },
        change: null,
        price: 4500,
        original_price: 4500,
        pre_discount_price: 4500,
        quantity: 3,
      }),
    );
    const seats = screen.getByLabelText("Seats");
    fill(amount(), "20");
    fill(seats, "2");
    fill(seats, "3");
    expect(amount()).toHaveProperty("value", "20");
    expect(await submitted()).toMatchObject({ quantity: 3, price_range: 6000, perceived_price_cents: 6000 });
  });

  it("names the new price when nothing else changes", async () => {
    renderManage(
      waiting({
        product: { options: [tier("crew", "Crew", 1200, true)] },
        change: { option_id: "crew", name: "Crew", recurrence: "monthly", quantity: 1, price: 1300 },
        price: 1500,
        original_price: 1500,
        pre_discount_price: 1500,
      }),
    );
    expect(notice()).toBe("Your membership changes to $13 a month on Jan 30, 2099.");
    expect(amount()).toHaveProperty("value", "13");
    // Another billing period and back brings the price that waits, not the one that the buyer pays now.
    const period = screen.getByLabelText("Recurrence");
    fill(period, "yearly");
    expect(amount()).toHaveProperty("value", "");
    fill(period, "monthly");
    expect(amount()).toHaveProperty("value", "13");
    expect(await submitted()).not.toHaveProperty("keep_current_plan");
  });

  it.each([
    {
      what: "the tier",
      change: { ...starterLater, option_id: "gone", name: "Solo" },
      sentence: "Your membership changes to Solo on Jan 30, 2099.",
    },
    {
      what: "the billing period",
      change: { ...starterLater, option_id: "crew", recurrence: "quarterly" },
      sentence: "Your membership changes to quarterly on Jan 30, 2099.",
    },
    {
      what: "the choice of seats",
      change: { ...starterLater, quantity: 2 },
      sentence: "Your membership changes to Starter, 2 seats on Jan 30, 2099.",
    },
  ])("only states the change when the seller no longer offers $what", async ({ change, sentence }) => {
    renderManage(waiting({ change }));
    expect(notice()).toBe(sentence);
    expect(chosenTier()).toBe("Crew");
    expect(await submitted()).not.toHaveProperty("keep_current_plan");
  });

  it("says that the change comes only after a restart when the membership is cancelled", async () => {
    renderManage(waiting({ alive: false, pending_cancellation: true }));
    expect(notice()).toBe(
      "If you restart, your membership changes to Starter on Jan 30, 2099. To keep what you have, choose Crew.",
    );
    fireEvent.click(screen.getByRole("radio", { name: "Crew" }));
    expect(await submitted("Restart membership")).toMatchObject({ variants: ["crew"], keep_current_plan: true });
  });

  it.each([
    { state: "has ended", overrides: { alive: false }, label: "Restart membership" },
    { state: "has a payment due", overrides: { is_overdue_for_charge: true }, label: "Update membership" },
  ])("opens on the plan the buyer has when the membership $state", async ({ overrides, label }) => {
    renderManage(waiting(overrides));
    expect(notice()).toBeUndefined();
    expect(chosenTier()).toBe("Crew");
    const request = await submitted(label);
    expect(request).toMatchObject({ variants: ["crew"], perceived_price_cents: 1200 });
    expect(request).not.toHaveProperty("keep_current_plan");
  });
});
