// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { isScrollIntoViewMessage } from "$app/widget/utils";

import {
  ConfigurationSelector,
  type ConfigurationSelectorHandle,
  type PriceSelection,
  type Product,
} from "$app/components/Product/ConfigurationSelector";

import pricingCases from "../../../../spec/fixtures/buyer_local_pricing.json";

afterEach(cleanup);

const versionedProduct: Product = {
  id: "product-id",
  permalink: "album",
  rental: null,
  options: [
    {
      id: "opt-listener",
      name: "Listener's Edition",
      quantity_left: 5,
      description: "Enjoy the complete album in a simple digital edition.",
      price_difference_cents: 0,
      recurrence_price_values: null,
      is_pwyw: false,
      duration_in_minutes: null,
    },
    {
      id: "opt-collector",
      name: "Collector's Edition",
      quantity_left: null,
      description: "",
      price_difference_cents: 500,
      recurrence_price_values: null,
      is_pwyw: false,
      duration_in_minutes: null,
    },
  ],
  currency_code: "usd",
  price_cents: 999,
  installment_plan: null,
  is_tiered_membership: false,
  is_legacy_subscription: false,
  is_quantity_enabled: false,
  is_multiseat_license: false,
  quantity_remaining: null,
  recurrences: null,
  pwyw: null,
  ppp_details: null,
  native_type: "digital",
};

const initialSelection: PriceSelection = {
  rent: false,
  optionId: "opt-listener",
  price: { error: false, value: null },
  quantity: 1,
  recurrence: null,
  callStartTime: null,
  payInInstallments: false,
};

const versionedOption = (index: number): Product["options"][number] => {
  const option = versionedProduct.options[index];
  if (!option) throw new Error(`versionedProduct has no option at index ${index}`);
  return option;
};

const renderSelector = (product: Product = versionedProduct) => {
  const Harness = () => {
    const [selection, setSelection] = React.useState(initialSelection);
    return (
      <ConfigurationSelector product={product} selection={selection} setSelection={setSelection} discount={null} />
    );
  };
  render(<Harness />);
};

const describedByTexts = (radio: HTMLElement) => {
  const describedBy = radio.getAttribute("aria-describedby");
  if (!describedBy) throw new Error("expected aria-describedby on the version radio");
  return describedBy.split(" ").map((id) => document.getElementById(id)?.textContent ?? "");
};

describe("version selector accessibility", () => {
  it("names the version picker and gives the group a single tab stop", () => {
    renderSelector();

    const radios = [
      ...screen.getByRole("radiogroup", { name: "Version" }).querySelectorAll<HTMLElement>('[role="radio"]'),
    ];

    expect(radios.map((radio) => radio.tabIndex)).toEqual([0, -1]);
  });

  it("names the coffee amount picker", () => {
    renderSelector({ ...versionedProduct, native_type: "coffee" });
    expect(screen.getByRole("radiogroup", { name: "Amount" })).toBeTruthy();
  });

  it("moves the version selection with the arrow keys", () => {
    renderSelector();
    const listenersEdition = screen.getByRole("radio", { name: "Listener's Edition" });
    const collectorsEdition = screen.getByRole("radio", { name: "Collector's Edition" });

    fireEvent.keyDown(listenersEdition, { key: "ArrowDown" });

    expect(document.activeElement).toBe(collectorsEdition);
    expect(collectorsEdition.getAttribute("aria-checked")).toBe("true");
    expect(listenersEdition.getAttribute("aria-checked")).toBe("false");
  });

  it("exposes price, stock, and description to screen readers via aria-describedby", () => {
    renderSelector();

    const texts = describedByTexts(screen.getByRole("radio", { name: "Listener's Edition" }));
    expect(texts).toHaveLength(3);
    expect(texts[0]).toContain("$9.99");
    expect(texts[1]).toBe("5 left");
    expect(texts[2]).toBe("Enjoy the complete album in a simple digital edition.");
  });

  it("omits the stock and description references when a version has neither", () => {
    renderSelector();

    const texts = describedByTexts(screen.getByRole("radio", { name: "Collector's Edition" }));
    expect(texts).toHaveLength(1);
    expect(texts[0]).toContain("$14.99");
  });

  it("focuses the first option radio when the buyer has not chosen yet", () => {
    const ref = React.createRef<ConfigurationSelectorHandle>();
    render(
      <ConfigurationSelector
        ref={ref}
        product={versionedProduct}
        selection={{ ...initialSelection, optionId: null }}
        setSelection={() => {}}
        discount={null}
      />,
    );

    ref.current?.focusRequiredInput();

    expect(document.activeElement).toBe(screen.getByRole("radio", { name: "Listener's Edition" }));
  });

  it("focuses the option radios rather than the price field when an option is still required", () => {
    const ref = React.createRef<ConfigurationSelectorHandle>();
    render(
      <ConfigurationSelector
        ref={ref}
        product={{ ...versionedProduct, pwyw: { suggested_price_cents: 500 } }}
        selection={{ ...initialSelection, optionId: null }}
        setSelection={() => {}}
        discount={null}
      />,
    );

    ref.current?.focusRequiredInput();

    expect(document.activeElement).toBe(screen.getByRole("radio", { name: "Listener's Edition" }));
  });

  it("skips a sold-out option when focusing the picker", () => {
    const ref = React.createRef<ConfigurationSelectorHandle>();
    render(
      <ConfigurationSelector
        ref={ref}
        product={{
          ...versionedProduct,
          options: [{ ...versionedOption(0), quantity_left: 0 }, versionedOption(1)],
        }}
        selection={{ ...initialSelection, optionId: null }}
        setSelection={() => {}}
        discount={null}
      />,
    );

    ref.current?.focusRequiredInput();

    expect(document.activeElement).toBe(screen.getByRole("radio", { name: "Collector's Edition" }));
  });

  it("leaves a sold-out cheaper option out of the advertised low price", () => {
    render(
      <ConfigurationSelector
        product={{
          ...versionedProduct,
          options: [{ ...versionedOption(0), quantity_left: 0 }, versionedOption(1)],
        }}
        selection={initialSelection}
        setSelection={() => {}}
        discount={null}
      />,
    );

    expect(document.querySelector("[itemprop='lowPrice']")?.textContent).toBe("14.99");
  });

  it("marks a fully closed membership sold out where the tiers render", () => {
    render(
      <ConfigurationSelector
        product={{
          ...versionedProduct,
          is_tiered_membership: true,
          options: [
            { ...versionedOption(0), quantity_left: 0 },
            { ...versionedOption(1), quantity_left: 0 },
          ],
        }}
        selection={initialSelection}
        setSelection={() => {}}
        discount={null}
      />,
    );

    expect(document.querySelector("[itemprop='availability']")?.textContent).toBe("https://schema.org/SoldOut");
    expect(document.querySelector("[itemprop='offerCount']")?.textContent).toBe("0");
    expect(document.querySelectorAll("[itemprop='offer']")).toHaveLength(0);
  });

  it("leaves a tier with no price for the selected recurrence out of the advertised low price", () => {
    render(
      <ConfigurationSelector
        product={{
          ...versionedProduct,
          is_tiered_membership: true,
          price_cents: 0,
          recurrences: {
            default: "monthly",
            enabled: [{ recurrence: "monthly", price_cents: 0, id: "monthly" }],
          },
          options: [
            { ...versionedOption(0), quantity_left: 5, recurrence_price_values: null },
            {
              ...versionedOption(1),
              quantity_left: 5,
              price_difference_cents: 0,
              recurrence_price_values: { monthly: { price_cents: 1500, suggested_price_cents: null } },
            },
          ],
        }}
        selection={{ ...initialSelection, recurrence: "monthly" }}
        setSelection={() => {}}
        discount={null}
      />,
    );

    expect(document.querySelector("[itemprop='lowPrice']")?.textContent).toBe("15");
    expect(document.querySelector("[itemprop='offerCount']")?.textContent).toBe("1");
    expect(document.querySelectorAll("[itemprop='offer']")).toHaveLength(1);
    expect(screen.getByRole("radio", { name: "Listener's Edition" }).getAttribute("itemprop")).toBeNull();
  });
});

describe("layout of the options", () => {
  const membership: Product = {
    ...versionedProduct,
    is_tiered_membership: true,
    price_cents: 0,
    recurrences: {
      default: "monthly",
      enabled: [
        { recurrence: "monthly", price_cents: 0, id: "monthly" },
        { recurrence: "yearly", price_cents: 0, id: "yearly" },
      ],
    },
    options: [
      {
        ...versionedOption(0),
        status: "Your current plan is $15 a month.",
        recurrence_price_values: {
          monthly: { price_cents: 1500, suggested_price_cents: null },
          yearly: { price_cents: 15000, suggested_price_cents: null },
        },
      },
    ],
  };
  const renderLayout = (props: Partial<React.ComponentProps<typeof ConfigurationSelector>>) =>
    render(
      <ConfigurationSelector
        product={membership}
        selection={{ ...initialSelection, recurrence: "monthly" }}
        setSelection={() => {}}
        discount={null}
        {...props}
      />,
    );

  it.each(["cards", "rows"] as const)("announces everything that an option says, as %s", (layout) => {
    renderLayout({ layout });

    const texts = describedByTexts(screen.getByRole("radio", { name: "Listener's Edition" }));
    expect(texts).toEqual([
      expect.stringContaining("$15 a month"),
      "5 left",
      "Enjoy the complete album in a simple digital edition.",
      "Your current plan is $15 a month.",
    ]);
  });

  it("puts a label in front of the billing period in rows", () => {
    renderLayout({ layout: "rows" });

    expect(screen.getByText("Billing period").tagName).toBe("LABEL");
    expect(screen.getByRole("combobox", { name: "Billing period" })).toBeTruthy();
  });

  it("writes the prices of the options as the page does", () => {
    renderLayout({ layout: "rows", formatPrice: (cents) => `US$${cents / 100}` });

    const [price] = describedByTexts(screen.getByRole("radio", { name: "Listener's Edition" }));
    expect(price).toContain("US$15 a month");
  });
});

describe("minimum spend in option previews", () => {
  const discount = {
    type: "percent" as const,
    percents: 30,
    product_ids: null,
    expires_at: null,
    minimum_quantity: null,
    duration_in_billing_cycles: null,
    minimum_amount_cents: 1_200,
  };

  it("keeps an option below the minimum at its full price", () => {
    render(<ConfigurationSelector product={versionedProduct} selection={initialSelection} discount={discount} />);

    expect(
      screen.getByRole("radio", { name: "Listener's Edition" }).querySelector('[itemprop="price"]')?.textContent,
    ).toBe("9.99");
    expect(
      screen.getByRole("radio", { name: "Collector's Edition" }).querySelector('[itemprop="price"]')?.textContent,
    ).toBe("10.49");
  });

  it("keeps a discount that the checkout validates against the full cart", () => {
    render(
      <ConfigurationSelector
        product={versionedProduct}
        selection={initialSelection}
        discount={discount}
        discountForSelection={() => discount}
      />,
    );

    expect(
      screen.getByRole("radio", { name: "Listener's Edition" }).querySelector('[itemprop="price"]')?.textContent,
    ).toBe("6.99");
  });
});

describe("option prices in the buyer's currency", () => {
  it.each(["cards", "rows"] as const)("takes a discount from the crossed-out price in %s", (layout) => {
    const pricing = pricingCases.find(({ name }) => name === "US dollars to euros at a real rate")?.pricing ?? null;
    render(
      <ConfigurationSelector
        layout={layout}
        product={{ ...versionedProduct, buyer_currency: "eur", buyer_local_pricing: pricing }}
        selection={initialSelection}
        discount={{
          type: "percent",
          percents: 30,
          product_ids: null,
          expires_at: null,
          minimum_quantity: null,
          duration_in_billing_cycles: null,
          minimum_amount_cents: null,
        }}
      />,
    );

    // $9.99 is €8.99 and $14.99 is €12.99.
    expect(describedByTexts(screen.getByRole("radio", { name: "Listener's Edition" }))[0]).toContain("€8.99 €6.29");
    expect(describedByTexts(screen.getByRole("radio", { name: "Collector's Edition" }))[0]).toContain("€12.99 €9.09");
  });
});

describe("discounts validated against the full cart", () => {
  it.each([
    {
      name: "minimum quantity across multiple options",
      discount: { type: "percent" as const, percents: 30, minimum_quantity: 2 },
      expectedPrice: "6.99",
    },
    {
      name: "allocated cart discount",
      discount: { type: "fixed" as const, cents: 500, once_per_cart: true, once_per_cart_amount_cents: 1500 },
      expectedPrice: "4.99",
    },
  ])("preserves the $name", ({ discount, expectedPrice }) => {
    const validatedDiscount = {
      product_ids: null,
      expires_at: null,
      minimum_quantity: null,
      duration_in_billing_cycles: null,
      minimum_amount_cents: null,
      ...discount,
    };
    render(
      <ConfigurationSelector
        product={versionedProduct}
        selection={initialSelection}
        discount={validatedDiscount}
        discountForSelection={() => validatedDiscount}
      />,
    );

    expect(
      screen.getByRole("radio", { name: "Listener's Edition" }).querySelector('[itemprop="price"]')?.textContent,
    ).toBe(expectedPrice);
  });
});

describe("scrolling the choices into view inside a widget frame", () => {
  afterEach(() => vi.restoreAllMocks());

  const scrollChoicesIntoView = () => {
    const ref = React.createRef<ConfigurationSelectorHandle>();
    render(
      <ConfigurationSelector
        ref={ref}
        product={versionedProduct}
        selection={initialSelection}
        setSelection={() => {}}
        discount={null}
      />,
    );
    ref.current?.scrollIntoView();
  };

  it("tells the page that hosts the frame where the choices are", () => {
    const postMessage = vi.fn();
    // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- only postMessage is called
    vi.spyOn(window, "parent", "get").mockReturnValue({ postMessage } as unknown as Window & typeof globalThis);

    scrollChoicesIntoView();

    expect(postMessage).toHaveBeenCalledOnce();
    expect(isScrollIntoViewMessage(postMessage.mock.calls[0]?.[0])).toBe(true);
  });

  it("posts nothing when the page is not in a frame", () => {
    const postMessage = vi.spyOn(window, "postMessage");
    scrollChoicesIntoView();
    expect(postMessage).not.toHaveBeenCalled();
  });
});
