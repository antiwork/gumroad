// @vitest-environment happy-dom
import type { Stripe } from "@stripe/stripe-js";
import { act, cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { cast } from "$app/utils/cast";
import { getCheckoutStripeInstance } from "$app/utils/stripe_loader";

import { parseAppearance } from "$app/components/Checkout/appearance";
import { type CheckoutTheme, CheckoutThemeProvider } from "$app/components/Checkout/checkoutTheme";
import { EmbeddedCheckoutFrame } from "$app/components/Checkout/EmbeddedCheckoutFrame";
import {
  STRIPE_ELEMENTS_MODE_FOR_PAYMENT_INTENT,
  type PaymentElementClientConfirmConfig,
  type PaymentElementConfig,
} from "$app/components/Checkout/payment";
import { PaymentElementInput, type PaymentElementController } from "$app/components/Checkout/PaymentElementInput";
import { showAlert } from "$app/components/server-components/Alert";

const elementsMounts = vi.hoisted<{
  currencies: string[];
  amounts: (number | undefined)[];
  paymentMethodTypes: (string[] | undefined)[];
  stripes: unknown[];
  unmounts: number;
}>(() => ({
  currencies: [],
  amounts: [],
  paymentMethodTypes: [],
  stripes: [],
  unmounts: 0,
}));

const elementsRender = vi.hoisted<{
  options: {
    loader?: string;
    paymentMethodCreation?: "manual";
    fonts?: unknown;
    setupFutureUsage?: "off_session";
    paymentMethodTypes?: string[];
    paymentMethodOptions?: { us_bank_account?: { verification_method?: string } };
    appearance?: {
      theme?: string;
      variables?: Record<string, string>;
      rules?: Record<string, Record<string, string>>;
    };
  } | null;
}>(() => ({ options: null }));

// Captures the options the PaymentElement was last rendered with, plus its onChange handler so
// tests can simulate the buyer selecting a payment-method row inside the element.
const paymentElementRender = vi.hoisted<{
  options: {
    fields?: { billingDetails?: unknown };
    defaultValues?: unknown;
    layout?: unknown;
    wallets?: unknown;
  } | null;
  onChange: ((event: { value: { type: string }; complete: boolean; empty: boolean }) => void) | null;
  onFocus: (() => void) | null;
  onLoadError: (() => void) | null;
  onLoaderStart: (() => void) | null;
  onReady: (() => void) | null;
  mounted: boolean;
  slow: boolean;
}>(() => ({
  options: null,
  onChange: null,
  onFocus: null,
  onLoadError: null,
  onLoaderStart: null,
  onReady: null,
  mounted: false,
  slow: false,
}));

vi.mock("@inertiajs/react", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@inertiajs/react")>()),
  Head: () => null,
}));

vi.mock("@stripe/react-stripe-js", async () => {
  const React = await import("react");
  const elements = { update: vi.fn() };
  const stripe = {};

  return {
    Elements: ({
      children,
      options,
      stripe,
    }: {
      children: React.ReactNode;
      stripe?: unknown;
      options: {
        currency: string;
        amount?: number;
        paymentMethodTypes?: string[];
        paymentMethodOptions?: { us_bank_account?: { verification_method?: string } };
        fonts?: unknown;
        setupFutureUsage?: "off_session";
        appearance?: {
          variables?: Record<string, string>;
          rules?: Record<string, Record<string, string>>;
        };
      };
    }) => {
      elementsRender.options = options;
      React.useEffect(() => {
        elementsMounts.currencies.push(options.currency);
        elementsMounts.amounts.push(options.amount);
        elementsMounts.paymentMethodTypes.push(options.paymentMethodTypes);
        elementsMounts.stripes.push(stripe);
        return () => {
          elementsMounts.unmounts += 1;
        };
      }, []);
      return children;
    },
    PaymentElement: ({
      onReady,
      options,
      onChange,
      onFocus,
      onLoadError,
      onLoaderStart,
    }: {
      onReady: () => void;
      options: { fields?: { billingDetails?: unknown } };
      onChange?: (event: { value: { type: string }; complete: boolean; empty: boolean }) => void;
      onFocus?: () => void;
      onLoadError?: () => void;
      onLoaderStart?: () => void;
    }) => {
      paymentElementRender.options = options;
      paymentElementRender.onChange = onChange ?? null;
      paymentElementRender.onFocus = onFocus ?? null;
      paymentElementRender.onLoadError = onLoadError ?? null;
      paymentElementRender.onLoaderStart = onLoaderStart ?? null;
      paymentElementRender.onReady = onReady;
      React.useEffect(() => {
        if (!paymentElementRender.slow) onReady();
      }, [onReady]);
      React.useEffect(() => {
        paymentElementRender.mounted = true;
        return () => {
          paymentElementRender.mounted = false;
        };
      }, []);
      return null;
    },
    useElements: () => elements,
    useStripe: () => stripe,
  };
});

vi.mock("$app/utils/stripe_loader", () => ({ getCheckoutStripeInstance: vi.fn() }));
vi.mock("$app/utils/styles", () => ({
  getCssVariable: (name: string) =>
    ({
      "gray-3": "0.5",
      "neutral-accent": "255 144 232",
      "neutral-border-alpha": prefersDark ? "0.35" : "1",
      "neutral-color": prefersDark ? "221 221 221" : "0 0 0",
      "neutral-danger": "220 52 30",
      "neutral-filled": prefersDark ? "0 0 0" : "255 255 255",
    })[name] ?? "9 9 9",
}));
vi.mock("$app/components/DesignSettings", () => ({ useFont: () => ({ name: "Inter", url: "inter.woff2" }) }));
vi.mock("$app/components/LoadingSpinner", () => ({ LoadingSpinner: () => <div role="progressbar" /> }));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));
vi.mock("$app/components/ui/Fieldset", () => ({
  Fieldset: ({ children }: { children: React.ReactNode }) => children,
}));

const elementsOptions: PaymentElementConfig = {
  stripe_elements_mode: STRIPE_ELEMENTS_MODE_FOR_PAYMENT_INTENT,
  currency: "usd",
  buyer_currency_presentment: true,
  payment_method_types: ["card"],
  payment_method_creation: "manual",
  stripe_link_enabled: true,
};

const methodForcedElementsOptions: PaymentElementClientConfirmConfig = {
  stripe_elements_mode: STRIPE_ELEMENTS_MODE_FOR_PAYMENT_INTENT,
  currency: "eur",
  buyer_currency_presentment: true,
  presentment_amount_cents: 1_500,
  listed_currency_display: { currency: "eur", subunit_to_unit: 100 },
  payment_method_types: ["card", "link", "ideal", "bancontact", "cashapp", "us_bank_account", "klarna", "alipay"],
  payment_method_list_token: "signed-method-list",
  stripe_link_enabled: true,
  stripe_connect_account_id: null,
};

const connectOptions: PaymentElementClientConfirmConfig = {
  ...methodForcedElementsOptions,
  currency: "usd",
  presentment_amount_cents: null,
  listed_currency_display: null,
  payment_method_types: ["card", "klarna"],
  payment_method_max_amount_cents: { klarna: 4_000_00 },
  stripe_connect_account_id: "acct_test",
};

const stripeFontsCssSource =
  "https://fonts.googleapis.com/css2?family=Domine:wght@400;600&family=Inter:wght@400;600&family=Merriweather:wght@400;600&family=Roboto%20Mono:wght@400;600&family=Roboto%20Slab:wght@400;600&display=swap";
const sellerTheme: CheckoutTheme = {
  accent_color: "#009a49",
  indicator_color: "#009a49",
  background_color: "#f8efe3",
  text_color: "#000000",
  danger_color: "#9b1c12",
  font_family: '"Roboto Mono", "ABC Favorit", monospace',
  border_radius: "0.25rem",
};
let prefersDark = false;

const props = {
  elementsOptions,
  walletsEnabled: false,
  flatLayout: false,
  disabled: false,
  defaultEmail: "buyer@example.com",
  defaultName: "Buyer",
  defaultCountry: "IN",
  hasShippingCart: false,
  invalid: false,
  onReady: vi.fn<(controller: PaymentElementController | null) => void>(),
};

describe("PaymentElementInput", () => {
  beforeEach(() => {
    prefersDark = false;
    vi.stubGlobal(
      "matchMedia",
      vi.fn(() => ({
        matches: prefersDark,
        addEventListener: vi.fn(),
        removeEventListener: vi.fn(),
      })),
    );
    elementsMounts.currencies = [];
    elementsMounts.amounts = [];
    elementsMounts.paymentMethodTypes = [];
    elementsMounts.stripes = [];
    elementsMounts.unmounts = 0;
    vi.mocked(getCheckoutStripeInstance).mockReset();
    elementsRender.options = null;
    props.onReady.mockClear();
    vi.mocked(showAlert).mockClear();
  });

  afterEach(() => {
    cleanup();
    vi.unstubAllGlobals();
  });

  it("keeps the mounted currency while a surcharge refresh is in flight", () => {
    const { rerender } = render(<PaymentElementInput {...props} amount={1_625} mountCurrency="cad" />);

    expect(elementsMounts.currencies).toEqual(["cad"]);

    rerender(<PaymentElementInput {...props} amount={null} mountCurrency={null} />);
    rerender(<PaymentElementInput {...props} amount={1_750} mountCurrency="cad" />);

    expect(elementsMounts.currencies).toEqual(["cad"]);
    expect(elementsMounts.unmounts).toBe(0);
  });

  it("uses the seller theme instead of CSS sampled before the Inertia head update", () => {
    render(
      <CheckoutThemeProvider value={{ theme: sellerTheme, stripe_fonts_css_source: stripeFontsCssSource }}>
        <PaymentElementInput {...props} amount={1_625} mountCurrency="usd" />
      </CheckoutThemeProvider>,
    );

    expect(elementsRender.options?.fonts).toEqual([
      { family: "Inter", src: "url(inter.woff2)" },
      { cssSrc: stripeFontsCssSource },
    ]);
    expect(elementsRender.options?.appearance?.variables).toMatchObject({
      colorText: "rgb(0,0,0)",
      colorTextPlaceholder: "rgb(0,0,0, 0.6)",
      colorBackground: "rgb(248,239,227)",
      colorDanger: "rgb(155,28,18)",
      colorPrimary: "rgb(0,0,0)",
      fontFamily: sellerTheme.font_family,
      focusOutline: "2px solid rgb(0,154,73)",
    });
    expect(elementsRender.options?.appearance?.rules?.[".Input"]?.borderColor).toBe("rgb(0,0,0)");
  });

  it("gives the card fields the look of the page around the checkout, and keeps a typed card when it changes", () => {
    const checkout = (appearance: ReturnType<typeof parseAppearance>) => (
      <CheckoutThemeProvider
        value={{ theme: appearance?.theme ?? null, stripe_fonts_css_source: stripeFontsCssSource, appearance }}
      >
        <PaymentElementInput {...props} flatLayout amount={1_625} mountCurrency="usd" />
      </CheckoutThemeProvider>
    );
    const { rerender } = render(
      checkout(
        parseAppearance({
          theme: "night",
          variables: { colorText: "#f5f5f7", colorBorder: "#2c2c31", borderRadius: "12px" },
          rules: { ".Input": { padding: "13px 14px" }, ".Tab": { border: "none" } },
        }),
      ),
    );

    expect(elementsRender.options?.appearance).toMatchObject({
      theme: "night",
      variables: { colorText: "#f5f5f7", borderRadius: "12px", fontSizeBase: "1rem" },
      rules: {
        ".Input": { borderColor: "#2c2c31", padding: "13px 14px" },
        ".Tab": { border: "none" },
        ".AccordionItem": { borderColor: "#2c2c31" },
      },
    });

    const light = parseAppearance({ theme: "stripe", variables: { colorText: "#111113" } });
    rerender(checkout(light));

    expect(elementsRender.options?.appearance?.theme).toBeUndefined();
    expect(elementsRender.options?.appearance?.variables).toMatchObject({ colorText: "#111113" });

    // Only what goes to Stripe is new here: the colors of our own page stay the same.
    rerender(checkout(light && { ...light, stripe: { variables: {}, rules: { ".Tab": { opacity: "0.5" } } } }));

    expect(elementsRender.options?.appearance?.rules?.[".Tab"]).toEqual({ opacity: "0.5" });
    expect(elementsMounts.unmounts).toBe(0);
  });

  it("draws the focus ring and selected-method marker from the floored indicator, not the saved accent", () => {
    const theme: CheckoutTheme = {
      ...sellerTheme,
      accent_color: "#ffffff",
      indicator_color: "#949494",
      background_color: "#ffffff",
    };

    render(
      <CheckoutThemeProvider value={{ theme, stripe_fonts_css_source: stripeFontsCssSource }}>
        <PaymentElementInput {...props} amount={1_625} mountCurrency="usd" />
      </CheckoutThemeProvider>,
    );

    expect(elementsRender.options?.appearance?.variables).toMatchObject({
      colorPrimary: "rgb(0,0,0)",
      focusOutline: "2px solid rgb(148,148,148)",
    });
    expect(elementsRender.options?.appearance?.rules).toMatchObject({
      ".AccordionItem--selected": { borderColor: "rgb(148,148,148)" },
      ".RadioIconOuter--checked": { stroke: "rgb(148,148,148)" },
      ".RadioIconInner--checked": { fill: "rgb(148,148,148)" },
    });
  });

  it("rounds the inputs and payment-method rows with the seller's radius", () => {
    render(
      <CheckoutThemeProvider
        value={{ theme: { ...sellerTheme, border_radius: "1rem" }, stripe_fonts_css_source: stripeFontsCssSource }}
      >
        <PaymentElementInput {...props} flatLayout amount={1_625} mountCurrency="usd" />
      </CheckoutThemeProvider>,
    );

    expect(elementsRender.options?.appearance?.variables?.borderRadius).toBe("1rem");
    expect(elementsRender.options?.appearance?.rules?.[".AccordionItem"]?.borderRadius).toBe("1rem");
  });

  it("gives Stripe's fields the spacing the seller chose", () => {
    render(
      <CheckoutThemeProvider
        value={{ theme: { ...sellerTheme, spacing: "0.28rem" }, stripe_fonts_css_source: stripeFontsCssSource }}
      >
        <PaymentElementInput {...props} flatLayout amount={1_625} mountCurrency="usd" />
      </CheckoutThemeProvider>,
    );

    expect(elementsRender.options?.appearance?.variables?.spacingUnit).toBe("0.28rem");
    expect(elementsRender.options?.appearance?.variables?.gridRowSpacing).toBe("1.12rem");
    expect(elementsRender.options?.appearance?.rules?.[".Input"]?.padding).toBe("0.84rem 1.12rem");
  });

  it("loads seller fonts before a cart-driven theme change without remounting", () => {
    const { rerender } = render(
      <CheckoutThemeProvider value={{ theme: null, stripe_fonts_css_source: stripeFontsCssSource }}>
        <PaymentElementInput {...props} amount={1_625} mountCurrency="usd" />
      </CheckoutThemeProvider>,
    );
    const initialFonts = elementsRender.options?.fonts;

    rerender(
      <CheckoutThemeProvider value={{ theme: sellerTheme, stripe_fonts_css_source: stripeFontsCssSource }}>
        <PaymentElementInput {...props} amount={1_625} mountCurrency="usd" />
      </CheckoutThemeProvider>,
    );

    expect(elementsMounts.currencies).toEqual(["usd"]);
    expect(elementsMounts.unmounts).toBe(0);
    expect(elementsRender.options?.fonts).toEqual(initialFonts);
    expect(elementsRender.options?.appearance?.variables?.fontFamily).toBe(sellerTheme.font_family);
  });

  it("restores the neutral palette when a cart becomes multi-seller", () => {
    const { rerender } = render(
      <CheckoutThemeProvider value={{ theme: sellerTheme, stripe_fonts_css_source: stripeFontsCssSource }}>
        <PaymentElementInput {...props} amount={1_625} mountCurrency="usd" />
      </CheckoutThemeProvider>,
    );

    rerender(
      <CheckoutThemeProvider value={{ theme: null, stripe_fonts_css_source: stripeFontsCssSource }}>
        <PaymentElementInput {...props} amount={1_625} mountCurrency="usd" />
      </CheckoutThemeProvider>,
    );

    expect(elementsMounts.currencies).toEqual(["usd"]);
    expect(elementsMounts.unmounts).toBe(0);
    expect(elementsRender.options?.appearance?.variables).toMatchObject({
      colorText: "rgb(0,0,0)",
      colorTextPlaceholder: "rgb(0,0,0, 0.5)",
      colorBackground: "rgb(255,255,255)",
      colorDanger: "rgb(220,52,30)",
      colorPrimary: "rgb(0,0,0)",
      fontFamily: 'Inter, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif',
      focusOutline: "2px solid rgb(255,144,232)",
    });
  });

  it("uses the immutable neutral dark tokens", () => {
    prefersDark = true;

    render(
      <CheckoutThemeProvider value={{ theme: null, stripe_fonts_css_source: stripeFontsCssSource }}>
        <PaymentElementInput {...props} amount={1_625} mountCurrency="usd" />
      </CheckoutThemeProvider>,
    );

    expect(elementsRender.options?.appearance?.variables).toMatchObject({
      colorText: "rgb(221,221,221)",
      colorTextPlaceholder: "rgb(221,221,221, 0.5)",
      colorBackground: "rgb(0,0,0)",
    });
    expect(elementsRender.options?.appearance?.rules?.[".Input"]?.borderColor).toBe("rgb(221,221,221, 0.35)");
  });

  it("remounts when the currency genuinely changes", () => {
    const { rerender } = render(<PaymentElementInput {...props} amount={1_625} mountCurrency="cad" />);

    // A definite canonical transition (loaded surcharges without a quote, or the buyer opting
    // to save the card) must still remount: Stripe cannot change the currency of a live
    // element, and the sheet must not keep presenting a currency the buyer won't be charged.
    rerender(<PaymentElementInput {...props} amount={1_300} mountCurrency="usd" />);

    expect(elementsMounts.currencies).toEqual(["cad", "usd"]);
    // The new Elements instance must be created with the amount that belongs to the new
    // currency, not the amount captured at the provider's first mount — 1625 is a CAD
    // total, and reusing it for the USD mount would send a wrong (and wrongly-denominated)
    // amount in the creation request.
    expect(elementsMounts.amounts).toEqual([1_625, 1_300]);
    expect(elementsMounts.unmounts).toBe(1);
  });

  it("remounts a listed-currency element onto a third-currency quote", () => {
    const { rerender } = render(
      <PaymentElementInput
        {...props}
        elementsOptions={methodForcedElementsOptions}
        amount={1_500}
        mountCurrency="eur"
      />,
    );

    rerender(
      <PaymentElementInput
        {...props}
        elementsOptions={methodForcedElementsOptions}
        amount={2_813}
        mountCurrency="cad"
      />,
    );

    expect(elementsMounts.currencies).toEqual(["eur", "cad"]);
    expect(elementsMounts.amounts).toEqual([1_500, 2_813]);
    expect(elementsMounts.unmounts).toBe(1);
    expect(elementsRender.options?.paymentMethodTypes).toEqual(["card", "link"]);
    expect(props.onReady.mock.lastCall?.[0]).toMatchObject({ mountCurrency: "cad" });
  });

  it("creates the INR remount's Elements with UPI in its paymentMethodTypes, and the USD mount without it", () => {
    // Stripe rejects a UPI-listed USD session, so UPI must be absent from the USD creation call
    // and appear only in the options the INR remount's new Elements instance is created with —
    // filtering in the helper alone is not enough if the provider stops passing the list through.
    const remountOptions: PaymentElementClientConfirmConfig = {
      stripe_elements_mode: STRIPE_ELEMENTS_MODE_FOR_PAYMENT_INTENT,
      currency: "usd",
      buyer_currency_presentment: true,
      presentment_amount_cents: null,
      listed_currency_display: null,
      payment_method_types: ["card", "link", "cashapp"],
      inr_local_methods: ["upi"],
      payment_method_list_token: "signed-list",
      stripe_link_enabled: true,
      stripe_connect_account_id: null,
    };
    const { rerender } = render(
      <PaymentElementInput {...props} elementsOptions={remountOptions} amount={1_625} mountCurrency="usd" />,
    );

    expect(elementsMounts.currencies).toEqual(["usd"]);
    expect(elementsMounts.paymentMethodTypes).toEqual([["card", "link", "cashapp"]]);

    rerender(<PaymentElementInput {...props} elementsOptions={remountOptions} amount={135_000} mountCurrency="inr" />);

    expect(elementsMounts.currencies).toEqual(["usd", "inr"]);
    expect(elementsMounts.paymentMethodTypes).toEqual([
      ["card", "link", "cashapp"],
      ["card", "link", "upi"],
    ]);
  });

  it("remounts Elements without UPI when the amount crosses UPI's cap, and with it when it drops back", () => {
    const inrListedOptions: PaymentElementClientConfirmConfig = {
      ...methodForcedElementsOptions,
      currency: "inr",
      presentment_amount_cents: 90_000_00,
      listed_currency_display: { currency: "inr", subunit_to_unit: 100 },
      payment_method_types: ["card", "link", "upi"],
      payment_method_max_amount_cents: { upi: 100_000_00 },
    };
    const { rerender } = render(
      <PaymentElementInput {...props} elementsOptions={inrListedOptions} amount={90_000_00} mountCurrency="inr" />,
    );
    rerender(
      <PaymentElementInput {...props} elementsOptions={inrListedOptions} amount={95_000_00} mountCurrency="inr" />,
    );

    expect(elementsMounts.unmounts).toBe(0);

    rerender(
      <PaymentElementInput {...props} elementsOptions={inrListedOptions} amount={100_000_01} mountCurrency="inr" />,
    );
    rerender(
      <PaymentElementInput {...props} elementsOptions={inrListedOptions} amount={99_000_00} mountCurrency="inr" />,
    );

    // Each new instance is created with the amount that crossed the cap, never the stale one.
    expect(elementsMounts.paymentMethodTypes).toEqual([
      ["card", "link", "upi"],
      ["card", "link"],
      ["card", "link", "upi"],
    ]);
    expect(elementsMounts.amounts).toEqual([90_000_00, 100_000_01, 99_000_00]);
    expect(elementsMounts.unmounts).toBe(2);
  });

  it("remounts Elements without Klarna when the amount leaves its window, and with it when the amount returns", () => {
    // Klarna's window is bounded at both ends; a mount that keeps Klarna below the floor or above
    // the cap makes Stripe reject the whole session, card included. The list assertions in
    // payment.test.ts cannot see the remount, so pin the creation calls here.
    const windowedOptions: PaymentElementClientConfirmConfig = {
      ...methodForcedElementsOptions,
      currency: "usd",
      presentment_amount_cents: 5_000,
      listed_currency_display: null,
      payment_method_types: ["card", "link", "klarna"],
      payment_method_max_amount_cents: { klarna: 4_000_00 },
      payment_method_min_amount_cents: { klarna: 1_00 },
    };
    const { rerender } = render(
      <PaymentElementInput {...props} elementsOptions={windowedOptions} amount={5_000} mountCurrency="usd" />,
    );

    expect(elementsMounts.paymentMethodTypes).toEqual([["card", "link", "klarna"]]);

    rerender(<PaymentElementInput {...props} elementsOptions={windowedOptions} amount={99} mountCurrency="usd" />);

    expect(elementsMounts.paymentMethodTypes).toEqual([
      ["card", "link", "klarna"],
      ["card", "link"],
    ]);

    // Still outside the window at the other end: no second remount, but the amount reaches the
    // live element so the buyer cannot confirm a charge the mounted session no longer matches.
    rerender(
      <PaymentElementInput {...props} elementsOptions={windowedOptions} amount={4_000_01} mountCurrency="usd" />,
    );

    expect(elementsMounts.unmounts).toBe(1);

    rerender(<PaymentElementInput {...props} elementsOptions={windowedOptions} amount={5_000} mountCurrency="usd" />);

    expect(elementsMounts.paymentMethodTypes).toEqual([
      ["card", "link", "klarna"],
      ["card", "link"],
      ["card", "link", "klarna"],
    ]);
    expect(elementsMounts.amounts).toEqual([5_000, 99, 5_000]);
    expect(elementsMounts.unmounts).toBe(2);
  });

  it("updates a USD mount's method list in place when Klarna enters or leaves at the same currency", () => {
    const usdOptions: PaymentElementClientConfirmConfig = {
      ...methodForcedElementsOptions,
      currency: "usd",
      payment_method_types: ["card", "link"],
      inr_local_methods: ["upi"],
      payment_method_max_amount_cents: { upi: 100_000_00 },
    };
    const withKlarna = { ...usdOptions, payment_method_types: ["card", "link", "klarna"] };
    const { rerender } = render(
      <PaymentElementInput {...props} elementsOptions={usdOptions} amount={5_000} mountCurrency="usd" />,
    );
    rerender(<PaymentElementInput {...props} elementsOptions={withKlarna} amount={6_000} mountCurrency="usd" />);

    expect(elementsRender.options?.paymentMethodTypes).toEqual(["card", "link", "klarna"]);

    rerender(<PaymentElementInput {...props} elementsOptions={usdOptions} amount={5_000} mountCurrency="usd" />);

    expect(elementsRender.options?.paymentMethodTypes).toEqual(["card", "link"]);
    expect(elementsMounts.paymentMethodTypes).toEqual([["card", "link"]]);
    expect(elementsMounts.unmounts).toBe(0);
  });

  it("creates an over-cap INR remount's Elements without UPI", () => {
    const remountOptions: PaymentElementClientConfirmConfig = {
      stripe_elements_mode: STRIPE_ELEMENTS_MODE_FOR_PAYMENT_INTENT,
      currency: "usd",
      buyer_currency_presentment: true,
      presentment_amount_cents: null,
      listed_currency_display: null,
      payment_method_types: ["card", "link"],
      inr_local_methods: ["upi"],
      payment_method_max_amount_cents: { upi: 100_000_00 },
      payment_method_list_token: "signed-list",
      stripe_link_enabled: true,
      stripe_connect_account_id: null,
    };
    const { rerender } = render(
      <PaymentElementInput {...props} elementsOptions={remountOptions} amount={199_900} mountCurrency="usd" />,
    );
    rerender(
      <PaymentElementInput {...props} elementsOptions={remountOptions} amount={191_948_00} mountCurrency="inr" />,
    );

    expect(elementsMounts.currencies).toEqual(["usd", "inr"]);
    expect(elementsMounts.paymentMethodTypes).toEqual([
      ["card", "link"],
      ["card", "link"],
    ]);
  });

  it("unmounts the element, reports no controller, and alerts when the element fails to load", () => {
    const { rerender } = render(<PaymentElementInput {...props} amount={1_625} mountCurrency="cad" />);

    expect(paymentElementRender.mounted).toBe(true);
    expect(props.onReady.mock.lastCall?.[0]).not.toBeNull();

    act(() => paymentElementRender.onLoadError?.());

    expect(paymentElementRender.mounted).toBe(false);
    expect(props.onReady).toHaveBeenLastCalledWith(null);
    expect(showAlert).toHaveBeenCalledWith(
      "Sorry, we couldn't load the payment form. Please refresh the page and try again.",
      "error",
    );

    rerender(<PaymentElementInput {...props} amount={1_300} mountCurrency="usd" />);

    expect(paymentElementRender.mounted).toBe(true);
    expect(props.onReady.mock.lastCall?.[0]).toMatchObject({ mountCurrency: "usd" });
  });

  it("keeps the place of the card fields until Stripe has them, and its spinner only until Stripe draws there", () => {
    paymentElementRender.slow = true;
    const { container, rerender } = render(<PaymentElementInput {...props} amount={null} mountCurrency="usd" />);
    const shown = () => ({
      place: container.querySelector("[class*=min-h-]")?.className.match(/min-h-\S+/u)?.[0],
      spinner: screen.queryByRole("progressbar") !== null,
    });
    const place = "min-h-[367px]";
    expect(shown()).toEqual({ place, spinner: true });

    rerender(<PaymentElementInput {...props} amount={1_625} mountCurrency="usd" />);
    expect(shown()).toEqual({ place, spinner: true });

    act(() => paymentElementRender.onLoaderStart?.());
    expect(shown()).toEqual({ place, spinner: false });

    act(() => paymentElementRender.onReady?.());
    expect(shown()).toEqual({ place: undefined, spinner: false });

    // Another currency needs new fields.
    rerender(<PaymentElementInput {...props} amount={2_200} mountCurrency="cad" />);
    expect(shown()).toEqual({ place, spinner: true });
    paymentElementRender.slow = false;
  });

  describe("in a frame on the seller's site", () => {
    const framed = (link = true) => (
      <EmbeddedCheckoutFrame>
        <PaymentElementInput
          {...props}
          elementsOptions={{ ...elementsOptions, stripe_link_enabled: link }}
          amount={1_625}
          mountCurrency="usd"
        />
      </EmbeddedCheckoutFrame>
    );
    const messages = vi.fn();
    const saysReady = (after = 1_000) => {
      act(() => vi.advanceTimersByTime(after));
      return messages.mock.calls.some(([message]) => cast<{ type: string }>(message).type === "ready");
    };
    let fieldsHeight = 0;
    const fieldsGrowTo = (height: number) => {
      fieldsHeight = height;
      act(() => {
        vi.advanceTimersByTime(50);
      });
    };
    const place = () => document.querySelector("[class*=min-h-]")?.className.match(/min-h-\S+/u)?.[0];

    beforeEach(() => {
      vi.useFakeTimers();
      messages.mockReset();
      vi.spyOn(window.parent, "postMessage").mockImplementation(messages);
      paymentElementRender.slow = true;
      fieldsHeight = 0;
      vi.spyOn(HTMLElement.prototype, "clientHeight", "get").mockImplementation(function (this: HTMLElement) {
        return Math.max(fieldsHeight, this.className.includes("min-h-") ? 232 : 0);
      });
    });

    afterEach(() => {
      paymentElementRender.slow = false;
      vi.restoreAllMocks();
      vi.useRealTimers();
    });

    it("is ready when all of Stripe's fields are there, and holds their place until then", () => {
      render(framed(false));
      expect(saysReady()).toBe(false);

      // Stripe says that it is ready when its frame is as tall as one field.
      fieldsHeight = 52;
      act(() => paymentElementRender.onReady?.());
      expect(saysReady(500)).toBe(false);
      expect(place()).toBe("min-h-[232px]");

      fieldsGrowTo(240);
      expect(place()).toBeUndefined();
      expect(saysReady(200)).toBe(true);
    });

    it("gives the place up at once for fields that are smaller than it", () => {
      render(framed(false));
      fieldsHeight = 36;
      act(() => paymentElementRender.onReady?.());
      expect(place()).toBe("min-h-[232px]");

      fieldsGrowTo(84);
      expect(place()).toBeUndefined();
    });

    it("waits a second at most for fields that do not grow", () => {
      render(framed(false));
      act(() => paymentElementRender.onReady?.());
      expect(saysReady(999)).toBe(false);
      expect(place()).toBe("min-h-[232px]");

      expect(saysReady(1)).toBe(false);
      expect(place()).toBeUndefined();
      expect(saysReady(200)).toBe(true);
    });

    it("leaves Link's part time to come after the card fields", () => {
      render(framed());
      expect(saysReady()).toBe(false);

      act(() => paymentElementRender.onReady?.());
      fieldsGrowTo(232);
      expect(saysReady(1_000)).toBe(false);
      expect(saysReady(200)).toBe(true);
    });

    it("does not keep the page around waiting for fields that will not come", () => {
      render(framed());
      expect(saysReady()).toBe(false);

      act(() => paymentElementRender.onLoadError?.());
      expect(saysReady()).toBe(true);
    });

    it("spins in a place as tall as the card fields until they are there", () => {
      render(framed());
      expect(screen.getByRole("progressbar")).toBeTruthy();
      expect(place()).toBe("min-h-[232px]");

      act(() => paymentElementRender.onReady?.());
      expect(screen.queryByRole("progressbar")).toBeNull();
    });

    it("leaves out Stripe's skeleton, which is taller than the fields, and only there", () => {
      render(framed());
      expect(elementsRender.options?.loader).toBe("never");
      cleanup();

      render(<PaymentElementInput {...props} amount={1_625} mountCurrency="usd" />);
      expect(elementsRender.options).not.toHaveProperty("loader");
    });
  });

  it("declares off-session future use for recurring UPI registration", () => {
    const { rerender } = render(<PaymentElementInput {...props} amount={100_000} mountCurrency="inr" />);

    expect(elementsRender.options?.setupFutureUsage).toBeUndefined();

    rerender(<PaymentElementInput {...props} amount={100_000} mountCurrency="inr" setupFutureUsage="off_session" />);

    expect(elementsRender.options?.setupFutureUsage).toBe("off_session");
    expect(elementsMounts.currencies).toEqual(["inr", "inr"]);
    expect(elementsMounts.unmounts).toBe(1);
  });

  it("relaxes billingDetails collection to auto while a wallet row is selected, and restores never on card", () => {
    render(<PaymentElementInput {...props} walletsEnabled flatLayout amount={1_000} mountCurrency="usd" />);

    // Card is the default selection: every billing-details field is pinned to "never" because
    // checkout's own form collects them and tokenization passes them explicitly.
    expect(paymentElementRender.options?.fields).toEqual({
      billingDetails: {
        name: "never",
        email: "never",
        phone: "never",
        address: {
          country: "never",
          postalCode: "never",
          state: "never",
          city: "never",
          line1: "never",
          line2: "never",
        },
      },
    });

    // The buyer selects the Apple Pay row: the wallet sheet supplies billing details and
    // tokenization passes none, so the fields must flip to "auto" — with "never" still in place
    // Stripe rejects the wallet tokenization with an IntegrationError.
    act(() => paymentElementRender.onChange?.({ value: { type: "apple_pay" }, complete: false, empty: false }));
    expect(paymentElementRender.options?.fields).toEqual({ billingDetails: "auto" });

    // Back to the card row: the "never" pinning (and with it the requirement to pass the
    // checkout form's billing details) must return.
    act(() => paymentElementRender.onChange?.({ value: { type: "card" }, complete: false, empty: false }));
    expect(paymentElementRender.options?.fields).toEqual({
      billingDetails: {
        name: "never",
        email: "never",
        phone: "never",
        address: {
          country: "never",
          postalCode: "never",
          state: "never",
          city: "never",
          line1: "never",
          line2: "never",
        },
      },
    });
  });

  it("has the element collect the street address (not name or email) inside the UPI pane on a digital cart", () => {
    render(<PaymentElementInput {...props} walletsEnabled flatLayout amount={100_000} mountCurrency="inr" />);

    // The buyer selects the UPI row. Stripe requires billing_details.name + a full street
    // address to confirm UPI, and the digital checkout form has no street-address fields — so
    // Stripe's pane collects the address itself (localized + validated) while checkout's
    // Country/ZIP fields hide for the selection (see SharedInputs in PaymentForm.tsx) so
    // nothing is asked for twice. Name and email stay "never": both remain checkout's own
    // fields — moving name into the pane would lose a name typed before switching (the pane
    // only applies defaultValues present when its fields first render — PR #6191 review) —
    // and tokenization passes them alongside (gumroad-private#933).
    act(() => paymentElementRender.onChange?.({ value: { type: "upi" }, complete: false, empty: false }));
    expect(paymentElementRender.options?.fields).toEqual({
      billingDetails: {
        name: "never",
        email: "never",
        phone: "never",
        address: "auto",
      },
    });
  });

  it("prefills the UPI pane's address form with the country checkout already knows", () => {
    render(<PaymentElementInput {...props} walletsEnabled amount={100_000} mountCurrency="inr" />);

    // The GeoIP-detected country and the buyer's known name/email ride along as defaultValues
    // from mount, so the pane's address form opens on the right country's format. (Name and
    // email render nothing in the pane — both fields are pinned to "never" — but Stripe ignores
    // defaults for unrendered fields, so passing them is harmless and keeps Link's email
    // prefill working.)
    act(() => paymentElementRender.onChange?.({ value: { type: "upi" }, complete: false, empty: false }));
    expect(paymentElementRender.options?.defaultValues).toEqual({
      billingDetails: { email: "buyer@example.com", name: "Buyer", address: { country: "IN" } },
    });
  });

  it("keeps tracking a name typed AFTER the buyer touched the element", () => {
    // Regression (PR #6191 review): the buyer clicks into the element (Card row) first, THEN
    // types their name into checkout's Full name field. Link's email prefill deliberately
    // freezes once the element is touched — but the name default must keep tracking the live
    // form value rather than freeze with it.
    vi.useFakeTimers();
    try {
      const { rerender } = render(
        <PaymentElementInput {...props} defaultName="" walletsEnabled amount={100_000} mountCurrency="inr" />,
      );

      // Buyer interacts with the element first — this freezes the Link email prefill.
      act(() => paymentElementRender.onFocus?.());
      // Then types their name into checkout's Full name field.
      rerender(
        <PaymentElementInput
          {...props}
          defaultName="Priya Sharma"
          walletsEnabled
          amount={100_000}
          mountCurrency="inr"
        />,
      );
      act(() => {
        vi.advanceTimersByTime(1_000);
      });
      // The element's options must carry the just-typed name, not a frozen snapshot.
      act(() => paymentElementRender.onChange?.({ value: { type: "upi" }, complete: false, empty: false }));
      expect(paymentElementRender.options?.defaultValues).toEqual({
        billingDetails: { email: "buyer@example.com", name: "Priya Sharma", address: { country: "IN" } },
      });
    } finally {
      vi.useRealTimers();
    }
  });

  it("keeps every UPI billing field on the checkout form for shippable carts", () => {
    render(
      <PaymentElementInput {...props} hasShippingCart walletsEnabled flatLayout amount={100_000} mountCurrency="inr" />,
    );

    // Shippable carts collect the full street address in checkout's shipping form, so the
    // element must not ask for the address a second time — everything stays "never" and
    // tokenization passes the form's values, exactly like a card payment.
    act(() => paymentElementRender.onChange?.({ value: { type: "upi" }, complete: false, empty: false }));
    expect(paymentElementRender.options?.fields).toEqual({
      billingDetails: {
        name: "never",
        email: "never",
        phone: "never",
        address: {
          country: "never",
          postalCode: "never",
          state: "never",
          city: "never",
          line1: "never",
          line2: "never",
        },
      },
    });
  });

  it("reports a null controller when the element unmounts, even mid-UPI-selection", () => {
    // PaymentForm relies on this contract to un-hide its Country/ZIP fields when the buyer
    // switches away from the element while UPI is selected — e.g. clicking "Use saved card"
    // unmounts this whole subtree, and the resulting onReady(null) is what resets the
    // mirrored paymentElementType back to "card" (see handlePaymentElementReady in
    // PaymentForm.tsx). Without the unmount notification the UPI field-hiding would strand.
    const { unmount } = render(<PaymentElementInput {...props} walletsEnabled amount={100_000} mountCurrency="inr" />);

    act(() => paymentElementRender.onChange?.({ value: { type: "upi" }, complete: false, empty: false }));
    expect(props.onReady.mock.lastCall?.[0]).not.toBeNull();

    unmount();
    expect(props.onReady).toHaveBeenLastCalledWith(null);
  });

  it("forwards element focus to onFocus, alongside the Link-prefill touch tracking", () => {
    // The flat payment-methods layout (flat_payment_methods) re-selects the card/wallet lane
    // from PayPal when the buyer interacts with the element. Clicks inside the element's iframe
    // never reach the surrounding DOM, so PaymentForm relies on this callback being wired
    // through to the underlying PaymentElement's focus event.
    const onFocus = vi.fn();
    render(<PaymentElementInput {...props} onFocus={onFocus} amount={1_000} mountCurrency="usd" />);

    act(() => paymentElementRender.onFocus?.());
    expect(onFocus).toHaveBeenCalledTimes(1);
  });

  it("renders the flat accordion with wallets pinned to never when the cart suppresses wallets", () => {
    // The flat layout is decoupled from the wallet rollout: a wallet-suppressed cart (e.g. the
    // buyer-currency presentment lane, disable_wallets) still renders the accordion payment-method
    // list — Apple Pay/Google Pay rows simply never appear.
    render(<PaymentElementInput {...props} flatLayout amount={1_000} mountCurrency="usd" />);

    expect(paymentElementRender.options?.layout).toEqual({
      type: "accordion",
      radios: false,
      spacedAccordionItems: true,
    });
    expect(paymentElementRender.options?.wallets).toEqual({ applePay: "never", googlePay: "never", link: "auto" });
  });

  it("renders the flat list as tabs, without hiding them, when a checkout without boxes asks for it", () => {
    render(<PaymentElementInput {...props} flatLayout tabs amount={1_000} mountCurrency="usd" />);

    expect(paymentElementRender.options?.layout).toEqual({ type: "tabs" });
    expect(elementsRender.options?.appearance?.rules).not.toHaveProperty([".Tab"]);
  });

  it("keeps the legacy tabs layout when the flat list is off", () => {
    // The CardElement-adjacent legacy shape: the element is purely an internal card form (tabs
    // layout, tabs hidden by the appearance rules) — the pre-flat-list behavior, byte-identical.
    render(<PaymentElementInput {...props} amount={1_000} mountCurrency="usd" />);

    expect(paymentElementRender.options?.layout).toEqual({ type: "tabs" });
  });

  it("asks Elements for the same ACH verification method the deferred intent carries", () => {
    const achOptions: PaymentElementClientConfirmConfig = {
      stripe_elements_mode: STRIPE_ELEMENTS_MODE_FOR_PAYMENT_INTENT,
      currency: "usd",
      presentment_amount_cents: null,
      listed_currency_display: null,
      payment_method_types: ["card", "link", "us_bank_account"],
      payment_method_list_token: "signed-ach-list",
      stripe_link_enabled: true,
      stripe_connect_account_id: null,
    };
    render(<PaymentElementInput {...props} elementsOptions={achOptions} amount={1_700} />);

    // The intent sets verification_method=instant server-side, so the Elements session must ask
    // for the same value or Stripe refuses the confirm.
    expect(elementsRender.options?.paymentMethodOptions).toEqual({
      us_bank_account: { verification_method: "instant" },
    });
  });

  it("omits the ACH verification option when the mounted list does not offer ACH", () => {
    render(<PaymentElementInput {...props} amount={1_700} />);

    expect(elementsRender.options?.paymentMethodOptions).toBeUndefined();
  });

  it("remounts Elements on the platform Stripe instance when a direct-charge cart leaves the client-confirm lane", async () => {
    const platformStripe = cast<Stripe>({});
    const connectStripe = cast<Stripe>({});
    vi.mocked(getCheckoutStripeInstance).mockImplementation((accountId) =>
      Promise.resolve(accountId ? connectStripe : platformStripe),
    );

    const { rerender } = render(
      <PaymentElementInput {...props} elementsOptions={connectOptions} amount={1_725} mountCurrency="usd" />,
    );

    expect(getCheckoutStripeInstance).toHaveBeenLastCalledWith(connectOptions.stripe_connect_account_id);
    expect(elementsMounts.stripes).toHaveLength(1);
    expect(await elementsMounts.stripes[0]).toBe(connectStripe);

    rerender(<PaymentElementInput {...props} amount={3_450} mountCurrency="usd" />);

    expect(getCheckoutStripeInstance).toHaveBeenLastCalledWith(null);
    expect(elementsMounts.unmounts).toBe(1);
    expect(elementsMounts.amounts).toEqual([1_725, 3_450]);
    expect(elementsMounts.stripes).toHaveLength(2);
    expect(await elementsMounts.stripes[1]).toBe(platformStripe);
    expect(props.onReady.mock.lastCall?.[0]).toMatchObject({ mountCurrency: "usd" });
  });

  describe("when an accepted offer moves the cart from client-confirm to server-confirm", () => {
    const platformOptions: PaymentElementClientConfirmConfig = { ...connectOptions, stripe_connect_account_id: null };

    it("keeps the typed card, on an element created ready for the move", () => {
      const { rerender } = render(
        <PaymentElementInput
          {...props}
          mayChangeLane
          elementsOptions={platformOptions}
          amount={1_000}
          mountCurrency="usd"
        />,
      );
      // Stripe refuses createPaymentMethod on an element that was not created with this.
      expect(elementsRender.options?.paymentMethodCreation).toBe("manual");

      rerender(<PaymentElementInput {...props} mayChangeLane amount={2_000} mountCurrency="usd" />);

      expect(elementsMounts.unmounts).toBe(0);
      expect(elementsRender.options).toMatchObject({ paymentMethodCreation: "manual", paymentMethodTypes: ["card"] });
    });

    it.each([
      { offer: "adds to", mayChangeLane: true },
      { offer: "replaces", mayChangeLane: false },
    ])("clears the ACH option when the offer $offer the product that made it", ({ mayChangeLane }) => {
      const achOptions = { ...platformOptions, payment_method_types: ["card", "us_bank_account"] };
      const { rerender } = render(
        <PaymentElementInput
          {...props}
          mayChangeLane
          elementsOptions={achOptions}
          amount={1_000}
          mountCurrency="usd"
        />,
      );
      expect(elementsRender.options?.paymentMethodOptions).toEqual({
        us_bank_account: { verification_method: "instant" },
      });

      rerender(<PaymentElementInput {...props} mayChangeLane={mayChangeLane} amount={2_000} mountCurrency="usd" />);

      expect(elementsMounts.unmounts).toBe(0);
      expect(elementsRender.options?.paymentMethodOptions).toEqual({});
    });

    it("remounts when the element was not created for it", () => {
      const { rerender } = render(
        <PaymentElementInput {...props} elementsOptions={platformOptions} amount={1_000} mountCurrency="usd" />,
      );
      expect(elementsRender.options?.paymentMethodCreation).toBeUndefined();

      rerender(<PaymentElementInput {...props} amount={2_000} mountCurrency="usd" />);

      expect(elementsMounts.unmounts).toBe(1);
      expect(elementsRender.options?.paymentMethodCreation).toBe("manual");
    });
  });

  it("uses the updated total when a cart edit makes a connected account eligible for Klarna", () => {
    const { rerender } = render(<PaymentElementInput {...props} amount={4_100_00} mountCurrency="usd" />);

    rerender(<PaymentElementInput {...props} amount={100_00} mountCurrency="usd" />);
    rerender(<PaymentElementInput {...props} elementsOptions={connectOptions} amount={100_00} mountCurrency="usd" />);

    expect(getCheckoutStripeInstance).toHaveBeenLastCalledWith(connectOptions.stripe_connect_account_id);
    expect(elementsMounts.amounts).toEqual([4_100_00, 100_00]);
    expect(elementsMounts.paymentMethodTypes).toEqual([["card"], ["card", "klarna"]]);
  });

  it("waits for the new quote when the Stripe account changes during a refresh", () => {
    const { rerender } = render(<PaymentElementInput {...props} amount={1_625} mountCurrency="cad" />);

    rerender(<PaymentElementInput {...props} elementsOptions={connectOptions} amount={null} mountCurrency={null} />);

    expect(props.onReady.mock.lastCall?.[0]).toBeNull();
    expect(elementsMounts.amounts).toEqual([1_625]);

    rerender(<PaymentElementInput {...props} elementsOptions={connectOptions} amount={1_300} mountCurrency="usd" />);

    expect(elementsMounts.amounts).toEqual([1_625, 1_300]);
    expect(elementsMounts.currencies).toEqual(["cad", "usd"]);
    expect(elementsMounts.unmounts).toBe(1);
  });

  it("does not remount Elements when the connect account id is unchanged", () => {
    const { rerender } = render(
      <PaymentElementInput {...props} elementsOptions={connectOptions} amount={1_725} mountCurrency="usd" />,
    );

    rerender(
      <PaymentElementInput
        {...props}
        elementsOptions={{ ...connectOptions, payment_method_types: ["card", "link"] }}
        amount={1_725}
        mountCurrency="usd"
      />,
    );

    expect(elementsMounts.unmounts).toBe(0);
    expect(elementsMounts.stripes).toHaveLength(1);
  });
});
