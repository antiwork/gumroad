// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { PLACEHOLDER_CART_ITEM } from "$app/utils/cart";

import FormPage, { FormPageProps } from "$app/components/CheckoutDashboard/FormPage";

vi.stubGlobal("Routes", new Proxy({}, { get: () => () => "#" }));

vi.mock("@inertiajs/react", () => ({
  useForm: <T,>(initial: T) => {
    const [data, setData] = React.useState(initial);
    return {
      data,
      setData: (key: keyof T, value: T[keyof T]) => setData((prev) => ({ ...prev, [key]: value })),
      processing: false,
      errors: {},
      put: vi.fn(),
      post: vi.fn(),
    };
  },
}));

vi.mock("$app/components/Checkout/PaymentForm", () => ({ PaymentForm: () => null }));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));
vi.mock("$app/utils/user_analytics", () => ({
  trackUserProductAction: vi.fn(),
  startTrackingForSeller: vi.fn(),
  trackBuyerCurrencyDisplayView: vi.fn(),
}));
vi.mock("$app/components/Product/Thumbnail", () => ({ Thumbnail: () => null }));
vi.mock("$app/components/useIsAboveBreakpoint", () => ({ useIsAboveBreakpoint: () => true }));
vi.mock("$app/components/useOriginalLocation", () => ({
  useOriginalLocation: () => "https://gumroad.com/checkout",
}));
vi.mock("$app/components/LoggedInUser", () => ({
  useLoggedInUser: () => ({ policies: { checkout_form: { update: true } } }),
}));
vi.mock("$app/components/CheckoutDashboard/PayPalConnectSection", () => ({ default: () => null }));

const props = (giftingDisabled: boolean, user: Partial<FormPageProps["user"]> = {}): FormPageProps => ({
  pages: [],
  user: {
    display_offer_code_field: false,
    recommendation_type: "no_recommendations",
    recommend_free_products: null,
    tipping_enabled: false,
    tax_inclusive_pricing_enabled: null,
    ach_payments_enabled: false,
    gifting_disabled: giftingDisabled,
    link_disabled: false,
    paypal_card_funding_disabled: false,
    checkout_design: null,
    ...user,
  },
  checkout_design_options: null,
  cart_item: PLACEHOLDER_CART_ITEM,
  card_product: null,
  custom_fields: [],
  products: [],
  paypal_connect: {
    email: null,
    charge_processor_merchant_id: null,
    charge_processor_verified: false,
    needs_email_confirmation: false,
    unsupported_countries: [],
    show_paypal_connect: false,
    allow_paypal_connect: false,
    paypal_disconnect_allowed: false,
    paypal_disconnect_removes_payout_rail: false,
    paypal_disconnect_blocks_publishing: false,
    payout_setup_method: "bank_account",
    adult_content_paypal_block: null,
    needs_dispute_permission: false,
  },
  connect_account_fee_info: { summary: "", items: [] },
});

describe("FormPage gifting preview", () => {
  afterEach(cleanup);

  it("shows the gift section in the preview when gifting is enabled", () => {
    render(<FormPage {...props(false)} />);
    expect(screen.queryByText("Give as a gift?")).not.toBeNull();
  });

  it("hides the gift section in the preview when gifting is disabled", () => {
    render(<FormPage {...props(true)} />);
    expect(screen.queryByText("Give as a gift?")).toBeNull();
  });

  // The reported bug: the preview kept the gift section until the page was saved and reloaded.
  it("updates the preview as soon as the toggle changes, before any save", () => {
    render(<FormPage {...props(false)} />);
    expect(screen.queryByText("Give as a gift?")).not.toBeNull();

    fireEvent.click(screen.getByRole("switch", { name: /purchase your products as gifts/u }));

    expect(screen.queryByText("Give as a gift?")).toBeNull();
  });
});

describe("FormPage payment method switches", () => {
  afterEach(cleanup);

  const switchFor = (name: RegExp) => screen.getByRole("switch", { name });

  it("offers Link and PayPal's card funding button by default", () => {
    render(<FormPage {...props(false)} />);

    expect(switchFor(/offer stripe link at checkout/iu)).toHaveProperty("checked", true);
    expect(switchFor(/show paypal's debit or credit card button/iu)).toHaveProperty("checked", true);
  });

  it("shows a seller who has switched both off as unchecked", () => {
    render(<FormPage {...props(false, { link_disabled: true, paypal_card_funding_disabled: true })} />);

    expect(switchFor(/offer stripe link at checkout/iu)).toHaveProperty("checked", false);
    expect(switchFor(/show paypal's debit or credit card button/iu)).toHaveProperty("checked", false);
  });
});

describe("FormPage free product ranking", () => {
  afterEach(cleanup);

  const name = /rank my free products alongside paid ones/iu;

  it("shows the saved choice and lets the seller change it", () => {
    render(<FormPage {...props(false, { recommendation_type: "own_products", recommend_free_products: false })} />);

    expect(screen.getByRole("switch", { name })).toHaveProperty("checked", false);
    fireEvent.click(screen.getByRole("switch", { name }));
    expect(screen.getByRole("switch", { name })).toHaveProperty("checked", true);
  });

  it("hides the switch while recommendations are off and keeps the choice", () => {
    render(<FormPage {...props(false, { recommendation_type: "own_products", recommend_free_products: true })} />);

    fireEvent.click(screen.getByLabelText("Don't recommend any products"));
    expect(screen.queryByRole("switch", { name })).toBeNull();

    fireEvent.click(screen.getByLabelText("Recommend my products"));
    expect(screen.getByRole("switch", { name })).toHaveProperty("checked", true);
  });

  it("hides the switch when the server does not offer it", () => {
    render(<FormPage {...props(false, { recommendation_type: "own_products" })} />);
    expect(screen.queryByRole("switch", { name })).toBeNull();
  });
});

describe("FormPage taxes", () => {
  afterEach(cleanup);

  const name = "Include tax in my prices";

  it("shows the saved choice and lets the seller change it", () => {
    render(<FormPage {...props(false, { tax_inclusive_pricing_enabled: false })} />);

    expect(screen.getByRole("switch", { name })).toHaveProperty("checked", false);
    fireEvent.click(screen.getByRole("switch", { name }));
    expect(screen.getByRole("switch", { name })).toHaveProperty("checked", true);
  });

  it("hides the section when the server does not offer the setting", () => {
    render(<FormPage {...props(false)} />);
    expect(screen.queryByRole("heading", { name: "Taxes" })).toBeNull();
    expect(screen.queryByRole("switch", { name })).toBeNull();
  });
});

describe("FormPage radio groups", () => {
  afterEach(cleanup);

  // Each option used to carry no `name`, so every option was its own native group: Tab stopped
  // on each of them and the fieldset's options were not announced as one choice set.
  it("gives each radio set one shared name, and keeps the two sets separate", () => {
    render(<FormPage {...props(false)} />);

    const groupNamed = (name: string) => screen.getByRole("group", { name });
    const radiosIn = (name: string) => within(groupNamed(name)).getAllByRole<HTMLInputElement>("radio");
    // The shared name of a set, failing the test if the options do not all agree on one.
    const sharedName = (radios: HTMLInputElement[]) => {
      const names = new Set(radios.map((radio) => radio.name));
      expect([...names]).toHaveLength(1);
      return radios[0]?.name ?? "";
    };

    const discountField = radiosIn("Add discount code field to purchase form");
    expect(discountField).toHaveLength(2);
    expect(sharedName(discountField)).not.toBe("");

    const recommendations = radiosIn("Product recommendations during checkout");
    expect(recommendations).toHaveLength(4);

    // Two sets, two names — a shared name across both would make them one group.
    expect(sharedName(recommendations)).not.toBe(sharedName(discountField));

    // One choice set still behaves as one: picking an option clears the other.
    const discountGroup = groupNamed("Add discount code field to purchase form");
    const never = within(discountGroup).getByLabelText<HTMLInputElement>("Never");
    const onlyIfAvailable = within(discountGroup).getByLabelText<HTMLInputElement>("Only if a discount is available");
    expect(never.checked).toBe(true);

    fireEvent.click(onlyIfAvailable);

    expect(onlyIfAvailable.checked).toBe(true);
    expect(never.checked).toBe(false);
  });
});

describe("FormPage design", () => {
  afterEach(cleanup);

  const storeTheme = {
    font: "Domine",
    background_color: "#ffffff",
    highlight_color: "#009a49",
    border_radius: "small",
  };
  const followsStore = { font: null, background_color: null, highlight_color: null, border_radius: null };
  const renderPage = (enabled: boolean, ownTheme = {}) =>
    render(
      <FormPage
        {...props(false, { checkout_design: { ...followsStore, ...ownTheme, enabled, spacing: "standard" } })}
        checkout_design_options={{
          fonts: ["ABC Favorit", "Inter", "Domine"],
          // A data: URL, so happy-dom loads the stylesheet without a network lookup.
          fonts_css_source: "data:text/css,",
          border_radii: { none: "0rem", small: "0.25rem", medium: "0.5rem", large: "1rem" },
          spacings: { compact: "0.22rem", standard: "0.25rem", spacious: "0.28rem" },
          store_theme: storeTheme,
        }}
      />,
    );
  const designSwitch = () => screen.getByRole("switch", { name: "Give checkout its own design" });
  const radio = (group: string, name: string | RegExp) =>
    within(screen.getByRole("radiogroup", { name: group })).getByRole("radio", { name });
  const previewStyle = () => {
    const wrapper = document.querySelector<HTMLElement>("[data-preview] > div");
    if (!wrapper) throw new Error("expected the preview");
    return wrapper.style;
  };
  const resetButton = () => screen.queryByRole("button", { name: "Use store font, colors and corners" });

  it("hides the section when the server does not offer the design", () => {
    render(<FormPage {...props(false)} />);
    expect(screen.queryByRole("heading", { name: "Design" })).toBeNull();
  });

  it("hides the controls and shows the store design while the switch is off", () => {
    renderPage(false);

    expect(designSwitch()).toHaveProperty("checked", false);
    expect(screen.queryByText(/checkout follows your store design/iu)).not.toBeNull();
    for (const name of ["Font", "Color presets", "Corners", "Spacing"])
      expect(screen.queryByRole("radiogroup", { name })).toBeNull();
    expect(previewStyle().fontFamily).toBe("Domine");
  });

  it("shows the store's value for each setting the seller has not changed", () => {
    renderPage(true, { font: "Inter" });

    expect(radio("Font", /^Inter/u).getAttribute("aria-checked")).toBe("true");
    expect(radio("Corners", "Small").getAttribute("aria-checked")).toBe("true");
    expect(previewStyle().fontFamily).toBe("Inter");
    expect(previewStyle().getPropertyValue("--radius")).toBe("0.25rem");
    expect(resetButton()).not.toBeNull();
  });

  it("marks each choice and shows it in the preview at once", () => {
    renderPage(false);
    fireEvent.click(designSwitch());

    const choices: [string, string | RegExp][] = [
      ["Font", /^Inter/u],
      ["Corners", "Large"],
      ["Spacing", "Compact"],
    ];
    for (const [group, name] of choices) {
      expect(radio(group, name).getAttribute("aria-checked")).toBe("false");
      fireEvent.click(radio(group, name));
      expect(radio(group, name).getAttribute("aria-checked")).toBe("true");
    }

    expect(previewStyle().fontFamily).toBe("Inter");
    expect(previewStyle().getPropertyValue("--radius")).toBe("1rem");
    expect(previewStyle().getPropertyValue("--spacing")).toBe("0.22rem");
    expect(previewStyle().getPropertyValue("--color-indicator")).toBe("rgb(var(--accent))");
  });

  it("selects the next spacing with the arrow keys", () => {
    renderPage(true);

    fireEvent.keyDown(radio("Spacing", "Standard"), { key: "ArrowRight" });

    expect(radio("Spacing", "Spacious").getAttribute("aria-checked")).toBe("true");
    expect(document.activeElement).toBe(radio("Spacing", "Spacious"));
  });

  it("puts the store values back, keeps the spacing and moves focus to the switch", () => {
    renderPage(true);
    fireEvent.click(radio("Spacing", "Compact"));
    expect(resetButton()).toBeNull();
    fireEvent.click(radio("Corners", "Large"));

    const button = resetButton();
    if (!button) throw new Error("expected the button");
    fireEvent.click(button);

    expect(radio("Corners", "Small").getAttribute("aria-checked")).toBe("true");
    expect(radio("Spacing", "Compact").getAttribute("aria-checked")).toBe("true");
    expect(resetButton()).toBeNull();
    expect(document.activeElement).toBe(designSwitch());
  });
});
