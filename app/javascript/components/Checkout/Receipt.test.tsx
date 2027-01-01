// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import type { ErrorLineItemResult, LineItemResult, SuccessfulLineItemResult } from "$app/data/purchase";
import { trackUserProductAction } from "$app/data/user_action_event";
import { cast } from "$app/utils/cast";

import type { CartItem } from "$app/components/Checkout/cartState";
import { LineItemResultEntry, Receipt } from "$app/components/Checkout/Receipt";
import { DomainSettingsProvider } from "$app/components/DomainSettings";

vi.mock("$app/components/Checkout/payment", () => ({
  useState: () => [
    { status: { type: "finished", paymentMethod: { type: "not-applicable" } }, email: "repeat.buyer@example.com" },
  ],
}));
let mockLoggedInUser: { id: string } | null = null;

vi.mock("$app/components/LoggedInUser", () => ({ useLoggedInUser: () => mockLoggedInUser }));
vi.mock("$app/data/user_action_event", () => ({ trackUserProductAction: vi.fn() }));

const domains = {
  scheme: "https",
  appDomain: "app.example.com",
  rootDomain: "example.com",
  shortDomain: "short.example.com",
  discoverDomain: "discover.example.com",
  thirdPartyAnalyticsDomain: "analytics.example.com",
  apiDomain: "api.example.com",
};

const failedResult = (overrides: Partial<Extract<ErrorLineItemResult, { error_code: string | null }>> = {}) =>
  ({
    success: false,
    error_message: "The transaction could not complete.",
    name: "Free download",
    formatted_price: null,
    error_code: "product_temporarily_blocked",
    is_tax_mismatch: false,
    card_country: null,
    ip_country: null,
    updated_product: null,
    ...overrides,
  }) satisfies ErrorLineItemResult;

const renderEntry = (result: ErrorLineItemResult) =>
  render(
    <DomainSettingsProvider value={domains}>
      <LineItemResultEntry name="Free download" result={result} />
    </DomainSettingsProvider>,
  );

describe("LineItemResultEntry for a failed line item", () => {
  beforeEach(() => {
    vi.stubGlobal("Routes", {
      login_url: ({ host, next }: { host: string; next: string }) =>
        `https://${host}/login?next=${encodeURIComponent(next)}`,
      checkout_url: ({ host }: { host: string }) => `https://${host}/checkout`,
    });
    window.history.replaceState({}, "", "/checkout?cart=1");
  });

  afterEach(() => {
    cleanup();
    vi.unstubAllGlobals();
  });

  it("keeps the generic message and offers the sign-in remedy when the server flags it", () => {
    renderEntry(failedResult({ owner_sign_in_remedy: true }));

    expect(screen.getByText("The transaction could not complete.")).toBeTruthy();
    expect(screen.getByText(/If you own this product,/u)).toBeTruthy();
    const link = screen.getByRole<HTMLAnchorElement>("link", { name: "sign in to Gumroad" });
    expect(link.getAttribute("href")).toBe(
      `https://app.example.com/login?next=${encodeURIComponent(window.location.href)}`,
    );
  });

  it("opens the sign-in link in the top window so a framed checkout can keep the login cookie", () => {
    renderEntry(failedResult({ owner_sign_in_remedy: true }));

    expect(screen.getByRole<HTMLAnchorElement>("link", { name: "sign in to Gumroad" }).getAttribute("target")).toBe(
      "_top",
    );
  });

  it("shows only the generic message when the server does not flag the remedy", () => {
    renderEntry(failedResult());

    expect(screen.getByText("The transaction could not complete.")).toBeTruthy();
    expect(screen.queryByText(/If you own this product,/u)).toBeNull();
    expect(screen.queryByRole("link", { name: "sign in to Gumroad" })).toBeNull();
  });

  it("shows only the generic message when the remedy flag is false", () => {
    renderEntry(failedResult({ owner_sign_in_remedy: false }));

    expect(screen.queryByRole("link", { name: "sign in to Gumroad" })).toBeNull();
  });

  it("leaves an unrelated risk error without the remedy", () => {
    renderEntry(failedResult({ error_code: "blocked_email_domain" }));

    expect(screen.getByText("The transaction could not complete.")).toBeTruthy();
    expect(screen.queryByRole("link", { name: "sign in to Gumroad" })).toBeNull();
  });

  it("sends the buyer of a refused printed copy back to the cart that the server kept", () => {
    const refusal = "We can't print and ship Book at this price. Remove the discount to buy the printed copy.";
    renderEntry(failedResult({ error_message: refusal, error_code: "lulu_price_too_low", cart_retained: true }));

    expect(screen.getByText(refusal)).toBeTruthy();
    expect(screen.queryByText(/without this code/u)).toBeNull();
    expect(screen.getByRole("link", { name: "Back to checkout" }).getAttribute("href")).toBe(
      "https://app.example.com/checkout",
    );
  });

  describe("refused new-customer code", () => {
    const refusal =
      "This code is only for new customers of this store. The account or email used for this order has a previous purchase.";
    const refused = (overrides: Partial<Extract<ErrorLineItemResult, { error_code: string | null }>> = {}) =>
      failedResult({
        error_message: refusal,
        error_code: "offer_code_invalid",
        new_customer_offer_code_refused: true,
        ...overrides,
      });

    it("sends the buyer back to the cart the server kept, where the code can be removed", () => {
      renderEntry(refused({ cart_retained: true }));

      expect(screen.getByText(refusal)).toBeTruthy();
      expect(screen.getByText("Go back to checkout to continue without this code.")).toBeTruthy();
      expect(screen.getByRole<HTMLAnchorElement>("link", { name: "Back to checkout" }).getAttribute("href")).toBe(
        "https://app.example.com/checkout",
      );
    });

    it("explains the refusal without a way back when the server did not keep the cart", () => {
      renderEntry(refused());

      expect(screen.getByText(refusal)).toBeTruthy();
      expect(screen.queryByText(/Go back to checkout/u)).toBeNull();
      expect(screen.queryByRole("link", { name: "Back to checkout" })).toBeNull();
    });

    it("leaves every other failure without the way back", () => {
      renderEntry(failedResult({ error_code: "offer_code_invalid" }));

      expect(screen.queryByRole("link", { name: "Back to checkout" })).toBeNull();
    });

    // A paid line is still being charged when the server decides the cart, so a later decline
    // leaves every line failed after the cart is already gone.
    it("offers no way back when every line failed but the server did not keep the cart", () => {
      const item = (name: string) =>
        cast<CartItem>({ product: { name, is_preorder: false, free_trial: null, creator: { id: "seller-1" } } });
      render(
        <DomainSettingsProvider value={domains}>
          <Receipt
            results={[
              { item: item("Pro Course"), result: refused() },
              {
                item: item("Starter Pack"),
                result: failedResult({ error_message: "Your card was declined.", error_code: "card_declined" }),
              },
            ]}
            discoverUrl="https://discover.example.com"
            canBuyerSignUp={false}
          />
        </DomainSettingsProvider>,
      );

      expect(screen.getByText(refusal)).toBeTruthy();
      expect(screen.getByText("Your card was declined.")).toBeTruthy();
      expect(screen.queryByText(/Go back to checkout/u)).toBeNull();
      expect(screen.queryByRole("link", { name: "Back to checkout" })).toBeNull();
    });
  });
});

describe("Receipt header", () => {
  beforeEach(() => vi.stubGlobal("Routes", { new_purchase_invoice_path: () => "/invoice" }));
  afterEach(() => {
    cleanup();
    vi.unstubAllGlobals();
  });

  const item = (name: string, seller = "seller-1") =>
    cast<CartItem>({
      product: {
        name,
        is_preorder: false,
        free_trial: null,
        creator: { id: seller, profile_url: `https://${seller}.example.com` },
      },
    });
  const succeeded = (overrides: Partial<SuccessfulLineItemResult>) =>
    cast<SuccessfulLineItemResult>({
      success: true,
      id: "purchase-1",
      email: "repeat.buyer@example.com",
      seller_id: "seller-1",
      seller_name: "Ana",
      price: "$0",
      currency_type: "usd",
      non_formatted_price: 0,
      is_free_purchase: true,
      variants_displayable: "",
      enabled_integrations: {},
      ...overrides,
    });
  const renderReceipt = (
    results: { item: CartItem; result: LineItemResult }[],
    props: Partial<React.ComponentProps<typeof Receipt>> = {},
  ) =>
    render(
      <DomainSettingsProvider value={domains}>
        <Receipt results={results} discoverUrl="https://discover.example.com" canBuyerSignUp={false} {...props} />
      </DomainSettingsProvider>,
    );

  it("says the buyer signed up with the seller for free when every purchase is free", () => {
    renderReceipt([
      { item: item("Starter Pack"), result: succeeded({}) },
      { item: item("Bonus Pack"), result: succeeded({ id: "purchase-2" }) },
    ]);

    expect(screen.getByRole("heading", { name: "You signed up with Ana for free" })).toBeTruthy();
    expect(screen.getByText("We emailed the details to repeat.buyer@example.com")).toBeTruthy();
  });

  it("keeps the purchase heading when the checkout includes a paid item", () => {
    renderReceipt([
      { item: item("Starter Pack"), result: succeeded({}) },
      {
        item: item("Pro Course"),
        result: succeeded({ id: "purchase-2", price: "$10", non_formatted_price: 1000, is_free_purchase: false }),
      },
    ]);

    expect(screen.getByRole("heading", { name: "Your purchase was successful!" })).toBeTruthy();
    expect(screen.getByText("We charged your card and sent a receipt to repeat.buyer@example.com")).toBeTruthy();
  });

  it("offers the invoice as a button on a paid purchase", () => {
    renderReceipt([
      {
        item: item("Pro Course"),
        result: succeeded({
          price: "$10",
          non_formatted_price: 1000,
          is_free_purchase: false,
        }),
      },
    ]);

    expect(screen.getByRole("link", { name: "Generate invoice" }).getAttribute("href")).toBe("/invoice");
  });

  // The invoice page renders for a $0 purchase too, so a free line keeps the same button.
  it("offers the invoice button on a free purchase", () => {
    renderReceipt([{ item: item("Starter Pack"), result: succeeded({}) }]);

    expect(screen.getByRole("link", { name: "Generate invoice" }).getAttribute("href")).toBe("/invoice");
  });

  it("closes to the store of the only seller", () => {
    renderReceipt([
      { item: item("Starter Pack"), result: succeeded({}) },
      { item: item("Pro Course"), result: failedResult({ error_code: "card_declined" }) },
    ]);

    expect(screen.getByRole("link", { name: "Close" }).getAttribute("href")).toBe("https://seller-1.example.com");
  });

  it("closes to Discover when the order is from several sellers", () => {
    renderReceipt([
      { item: item("Starter Pack"), result: succeeded({}) },
      { item: item("Pro Course", "seller-2"), result: succeeded({ id: "purchase-2", seller_id: "seller-2" }) },
    ]);

    expect(screen.getByRole("link", { name: "Close" }).getAttribute("href")).toBe("https://discover.example.com");
  });

  it("leaves the title and the way out to the seller's page in a frame", () => {
    const bought = [{ item: item("Starter Pack"), result: succeeded({ is_free_purchase: false }) }];
    renderReceipt(bought);
    expect(screen.getByText("Checkout")).toBeTruthy();
    expect(screen.getByRole("link", { name: "Close" })).toBeTruthy();
    cleanup();

    renderReceipt(bought, { discoverUrl: null });
    expect(screen.queryByText("Checkout")).toBeNull();
    expect(screen.queryByLabelText("Close")).toBeNull();
    expect(screen.getByRole("heading", { level: 2 }).textContent).toBe("Your purchase was successful!");
  });

  it("stands in the page box of the form in a frame, so a look gives both the same padding", () => {
    const bought = [{ item: item("Starter Pack"), result: succeeded({}) }];
    renderReceipt(bought);
    expect(document.querySelector("[data-slot=checkout-page]")).toBeNull();
    cleanup();

    renderReceipt(bought, { discoverUrl: null });
    expect(document.querySelector("[data-slot=checkout-page]")?.firstElementChild?.getAttribute("data-slot")).toBe(
      "card",
    );
  });

  it("keeps one space between the name of a line and how many were bought", () => {
    const bought = { show_quantity: true, quantity: 3 };
    renderReceipt([
      { item: item("Team chat"), result: succeeded({ ...bought, variants_displayable: "(Seat)" }) },
      { item: item("Notebook"), result: succeeded(bought) },
    ]);

    expect(screen.getAllByRole("heading", { level: 3 }).map((name) => name.textContent)).toEqual([
      "Team chat (Seat) × 3",
      "Notebook × 3",
    ]);
  });

  it("writes US dollars as the checkout does, in the price, the shipping and the tax", () => {
    const charges = {
      is_free_purchase: false,
      has_shipping_to_show: true,
      has_sales_tax_to_show: true,
      sales_tax_label: "Sales tax",
    };
    const prices = () => [...document.querySelectorAll(".receipt-price")].map((price) => price.textContent);
    const usd = { ...charges, price: "$12 a month", shipping_amount: "$4", sales_tax_amount: "$1.07" };
    renderReceipt([{ item: item("Coffee"), result: succeeded(usd) }]);
    expect(prices()).toEqual(["US$12 a month", "US$4", "US$1.07"]);
    cleanup();

    const cad = { ...charges, price: "$16 a month", shipping_amount: "$5", sales_tax_amount: "$1.40" };
    renderReceipt([{ item: item("Coffee"), result: succeeded({ ...cad, buyer_presentment_currency: "CAD" }) }]);
    expect(prices()).toEqual(["$16 a month", "$5", "$1.40"]);
  });

  describe("when a part was refused and can be paid again", () => {
    const refused = (name: string, error_code: string | null = null) => ({
      item: item(name),
      result: failedResult({ error_code, formatted_price: "$10" }),
    });
    const paid = {
      item: item("Pro Course"),
      result: succeeded({ price: "$25", non_formatted_price: 2500, is_free_purchase: false }),
    };
    const names = () => screen.getAllByRole("heading", { level: 3 }).map((heading) => heading.textContent?.trim());

    it("says what was charged and offers to pay for the refused item, in its own block", () => {
      const onRetry = vi.fn();
      renderReceipt([paid, refused("Starter Pack")], { discoverUrl: null, onRetry });

      expect(screen.getByRole("heading", { level: 2 }).textContent).toBe("Some items weren't paid for");
      expect(
        screen.getByText("We charged your card for the rest and sent a receipt to repeat.buyer@example.com"),
      ).toBeTruthy();
      expect(names()).toEqual(["Starter Pack", "Pro Course"]);
      expect(screen.getAllByText("Not charged")).toHaveLength(1);
      expect(screen.queryByText("US$10")).toBeNull();
      expect(screen.getByText("US$25")).toBeTruthy();
      const pay = screen.getByRole("button", { name: "Pay for this item" });
      expect(pay.closest("section")?.querySelector("h3")?.textContent).toBe("Starter Pack");
      fireEvent.click(pay);
      expect(onRetry).toHaveBeenCalledTimes(1);
    });

    it("pays for several refused items with one button, below the last of them", () => {
      renderReceipt([refused("Starter Pack"), paid, refused("Field notes", "product_sold_out")], {
        discoverUrl: null,
        onRetry: vi.fn(),
      });

      expect(names()).toEqual(["Starter Pack", "Field notes", "Pro Course"]);
      expect(screen.getAllByText("Not charged")).toHaveLength(2);
      const pay = screen.getByRole("button", { name: "Pay for the remaining items" });
      expect(pay.closest("section")?.querySelector("h3")?.textContent).toBe("Field notes");
      expect(screen.getAllByRole("button")).toHaveLength(1);
    });

    it.each(["product_sold_out", "variant_sold_out"])("offers nothing to pay for after %s", (error_code) => {
      renderReceipt([paid, refused("Starter Pack", error_code)], { discoverUrl: null, onRetry: vi.fn() });

      expect(screen.getByText("Not charged")).toBeTruthy();
      expect(screen.queryByRole("button")).toBeNull();
    });

    it("keeps the summary with the price and the order of the lines when there is no retry", () => {
      renderReceipt([paid, refused("Starter Pack")]);

      expect(screen.getByRole("heading", { level: 2 }).textContent).toBe("Summary");
      expect(screen.getByText("We charged your card and sent a receipt to repeat.buyer@example.com")).toBeTruthy();
      expect(names()).toEqual(["Pro Course", "Starter Pack"]);
      expect(screen.getByText("US$10")).toBeTruthy();
      expect(screen.queryByText("Not charged")).toBeNull();
      expect(screen.queryByRole("button", { name: /^Pay/u })).toBeNull();
    });
  });

  describe("in-app browser notice", () => {
    const notice = /This can happen when this page is open inside another app/u;
    const declined = failedResult({ error_message: "Your card was declined.", error_code: null });

    beforeEach(() => {
      vi.spyOn(window.navigator, "userAgent", "get").mockReturnValue("Mozilla/5.0 (iPhone) Instagram 300.0");
    });

    it("shows once when the payment failed, however many lines failed", () => {
      renderReceipt([
        { item: item("Starter Pack"), result: declined },
        { item: item("Pro Course"), result: declined },
      ]);

      expect(screen.getAllByText(notice)).toHaveLength(1);
    });

    it.each(["card_declined_insufficient_funds", "requires_authentication", "2046"])(
      "shows for the %s failure",
      (error_code) => {
        renderReceipt([{ item: item("Starter Pack"), result: failedResult({ error_code }) }]);

        expect(screen.getByText(notice)).toBeTruthy();
      },
    );

    it.each(["product_sold_out", "offer_code_invalid", "blocked_ip_address"])(
      "stays hidden for %s, which no other browser can fix",
      (error_code) => {
        renderReceipt([{ item: item("Starter Pack"), result: failedResult({ error_code }) }]);

        expect(screen.queryByText(notice)).toBeNull();
      },
    );

    it("stays hidden when another line was paid", () => {
      renderReceipt([
        { item: item("Starter Pack"), result: succeeded({}) },
        { item: item("Pro Course"), result: declined },
      ]);

      expect(screen.queryByText(notice)).toBeNull();
    });

    it("stays hidden in a normal browser", () => {
      vi.spyOn(window.navigator, "userAgent", "get").mockReturnValue("Mozilla/5.0 (iPhone) Version/17.0 Safari/604.1");
      renderReceipt([{ item: item("Starter Pack"), result: declined }]);

      expect(screen.queryByText(notice)).toBeNull();
    });
  });

  describe("tracking a click on view content", () => {
    const withContent = () =>
      renderReceipt([
        {
          item: item("Starter Pack"),
          result: succeeded({
            content_url: "/content",
            view_content_button_text: "View content",
            permalink: "starter",
          }),
        },
      ]);

    afterEach(() => {
      mockLoggedInUser = null;
      vi.mocked(trackUserProductAction).mockClear();
    });

    it("does not track the click for a guest", () => {
      withContent();
      fireEvent.click(screen.getByRole("link", { name: "View content" }));

      expect(trackUserProductAction).not.toHaveBeenCalled();
    });

    it("tracks the click for a logged-in buyer", () => {
      mockLoggedInUser = { id: "user-1" };
      withContent();
      fireEvent.click(screen.getByRole("link", { name: "View content" }));

      expect(trackUserProductAction).toHaveBeenCalledWith({ name: "receipt_view_content", permalink: "starter" });
    });
  });
});
