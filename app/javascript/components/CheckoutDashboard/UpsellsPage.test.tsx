// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({
  canEdit: true,
  getUpsellOrder: vi.fn(),
  saveUpsellOrder: vi.fn(),
  showAlert: vi.fn(),
}));

vi.mock("$app/data/upsells", async (importOriginal) => ({
  ...(await importOriginal<typeof import("$app/data/upsells")>()),
  getStatistics: () => new Promise(() => {}),
  getUpsellOrder: mocks.getUpsellOrder,
  saveUpsellOrder: mocks.saveUpsellOrder,
}));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: mocks.showAlert }));
vi.mock("$app/components/CheckoutDashboard/Layout", () => ({
  Layout: ({ children, actions }: { children: React.ReactNode; actions?: React.ReactNode }) => (
    <div>
      {actions}
      {children}
    </div>
  ),
}));
vi.mock("$app/components/LoggedInUser", () => ({
  useLoggedInUser: () => ({ policies: { upsell: { create: mocks.canEdit } } }),
}));
vi.mock("$app/components/SortableList", () => ({
  ReorderingHandle: () => null,
  SortableList: ({
    currentOrder,
    onReorder,
    children,
  }: {
    currentOrder: string[];
    onReorder: (ids: string[]) => void;
    children: React.ReactNode;
  }) => (
    <>
      <button onClick={() => onReorder([...currentOrder].reverse())}>Reverse</button>
      {children}
    </>
  ),
}));

import { ResponseError } from "$app/utils/request";

import UpsellsPage, { type Upsell } from "$app/components/CheckoutDashboard/UpsellsPage";

vi.stubGlobal("SSR", false);

const upsell = (id: string, paused = false): Upsell => ({
  id,
  name: id,
  text: "",
  description: "",
  universal: false,
  cross_sell: true,
  replace_selected_products: false,
  offer_matching_version: false,
  paused,
  product: { id: "product", name: "Product", currency_type: "usd", variant: null },
  discount: null,
  selected_products: [],
  upsell_variants: [],
});

const renderPage = ({ upsells = [upsell("First"), upsell("Second")], pages = 1, canReorder = true } = {}) =>
  render(
    <UpsellsPage
      pages={["upsells"]}
      upsells={upsells}
      products={[]}
      pagination={{ page: 1, pages }}
      can_offer_other_sellers_products={false}
      can_reorder={canReorder}
    />,
  );

const button = (name: string) => screen.getByRole<HTMLButtonElement>("button", { name });
const upsellsInModal = () =>
  screen.getAllByRole("listitem").map((row) => within(row).getByText(/First|Second/u).textContent);

beforeEach(() => {
  mocks.canEdit = true;
  mocks.getUpsellOrder.mockReset().mockResolvedValue([upsell("Second"), upsell("First", true)]);
  mocks.saveUpsellOrder.mockReset().mockResolvedValue(undefined);
  mocks.showAlert.mockReset();
});

afterEach(() => cleanup());

it.each([
  { shown: true, when: "there are two upsells", page: {} },
  { shown: true, when: "the other upsells are on another page", page: { upsells: [upsell("First")], pages: 2 } },
  { shown: false, when: "there is one upsell", page: { upsells: [upsell("First")] } },
  { shown: false, when: "the setting is off", page: { canReorder: false } },
])("shows Reorder: $shown when $when", ({ shown, page }) => {
  renderPage(page);
  expect(screen.queryByRole("button", { name: "Reorder" }) !== null).toBe(shown);
});

it("does not let a team member who cannot edit upsells reorder them", () => {
  mocks.canEdit = false;
  renderPage();
  expect(button("Reorder").disabled).toBe(true);
});

it("saves the order that the seller drags the upsells into", async () => {
  renderPage();
  fireEvent.click(button("Reorder"));
  await waitFor(() => expect(upsellsInModal()).toEqual(["Second", "First"]));
  expect(within(screen.getByRole("dialog")).getAllByText("Paused")).toHaveLength(1);

  fireEvent.click(button("Reverse"));
  expect(upsellsInModal()).toEqual(["First", "Second"]);
  fireEvent.click(button("Save"));

  await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
  expect(mocks.saveUpsellOrder).toHaveBeenCalledExactlyOnceWith(["First", "Second"]);
  expect(mocks.showAlert).toHaveBeenCalledExactlyOnceWith("Changes saved!", "success");
});

it("keeps the new order on the screen when saving fails", async () => {
  mocks.saveUpsellOrder.mockRejectedValue(new ResponseError("Something went wrong."));
  renderPage();
  fireEvent.click(button("Reorder"));
  fireEvent.click(await screen.findByRole("button", { name: "Reverse" }));
  fireEvent.click(button("Save"));

  await waitFor(() => expect(mocks.showAlert).toHaveBeenCalledExactlyOnceWith("Something went wrong.", "error"));
  expect(upsellsInModal()).toEqual(["First", "Second"]);
  expect(button("Save").disabled).toBe(false);
});

it("closes when the upsells do not load", async () => {
  mocks.getUpsellOrder.mockRejectedValue(new ResponseError("Something went wrong."));
  renderPage();
  fireEvent.click(button("Reorder"));

  await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
  expect(mocks.showAlert).toHaveBeenCalledExactlyOnceWith("Something went wrong.", "error");
});
