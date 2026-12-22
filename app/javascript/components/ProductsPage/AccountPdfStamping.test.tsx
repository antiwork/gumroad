// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, expect, it, vi } from "vitest";

import { AccountPdfStamping } from "$app/components/ProductsPage/AccountPdfStamping";
import { HeaderButtons } from "$app/components/ProductsPage/HeaderButtons";

vi.mock("@inertiajs/react", () => ({ usePage: () => ({ props: { has_products: true, can_create_product: true } }) }));
vi.mock("$app/components/Search", () => ({ Search: () => null }));
vi.mock("$app/components/NavigationButton", () => ({ NavigationButtonInertia: () => null }));
vi.mock("$app/components/ui/PageHeader", () => ({ InHeaderNav: () => null }));

Object.assign(globalThis, {
  SSR: false,
  Routes: { new_product_path: () => "/products/new", products_pdf_stamping_path: () => "/products/pdf_stamping" },
});

const state = vi.hoisted(() => ({
  requests: new Array<{ method: string; url: string; data: Record<string, unknown> }>(),
  responses: new Array<unknown>(),
  alerts: new Array<{ message: string; status: string }>(),
}));

vi.mock("$app/utils/request", () => ({
  request: (settings: { method: string; url: string; data: Record<string, unknown> }) => {
    state.requests.push(settings);
    return Promise.resolve({ ok: true, json: () => Promise.resolve(state.responses.shift()) });
  },
  ResponseError: class ResponseError extends Error {},
}));

vi.mock("$app/components/server-components/Alert", () => ({
  showAlert: (message: string, status: string) => state.alerts.push({ message, status }),
}));

beforeEach(() => {
  state.requests = [];
  state.responses = [];
  state.alerts = [];
});

afterEach(cleanup);

const openConfirmation = async () => {
  render(<AccountPdfStamping />);
  fireEvent.click(screen.getByRole("button", { name: "Stamp PDFs" }));
  return screen.findByRole("button", { name: "Turn on stamping" });
};

it("follows the server cursor and reports counts from every product page", async () => {
  state.responses.push(
    {
      stamped_count: 2,
      already_stamped_count: 1,
      unstampable_count: 1,
      products_changed: 1,
      run_id: "same-run",
      next_cursor: 42,
    },
    {
      stamped_count: 1,
      already_stamped_count: 2,
      unstampable_count: 0,
      products_changed: 1,
      products_queued: 1,
      next_cursor: null,
    },
  );

  fireEvent.click(await openConfirmation());

  await waitFor(() => expect(state.requests).toHaveLength(2));
  expect(state.requests).toEqual([
    { method: "POST", url: "/products/pdf_stamping", accept: "json", data: {} },
    { method: "POST", url: "/products/pdf_stamping", accept: "json", data: { cursor: 42, run_id: "same-run" } },
  ]);
  await waitFor(() => expect(state.alerts).toHaveLength(1));
  expect(state.alerts[0]?.message).toContain("3 PDFs in 2 products");
  expect(state.alerts[0]?.message).toContain("1 product in the background");
  expect(state.alerts[0]?.message).toContain("Stamping was already on for 3 PDFs. We skipped 1 PDF");
});

it("does not change anything when the seller cancels", async () => {
  await openConfirmation();
  fireEvent.click(screen.getByRole("button", { name: "Cancel" }));

  expect(state.requests).toHaveLength(0);
});

it("only offers stamping in the active product list", () => {
  const props = { query: "", setQuery: vi.fn() };
  const { rerender } = render(<HeaderButtons {...props} />);
  expect(screen.queryByRole("button", { name: /Stamp PDFs/u })).toBeNull();

  rerender(<HeaderButtons {...props} showPdfStamping />);
  expect(screen.getByRole("button", { name: /Stamp PDFs/u })).toBeTruthy();
});

it("warns the seller when a product failed on an earlier page", async () => {
  state.responses.push(
    {
      stamped_count: 0,
      already_stamped_count: 0,
      unstampable_count: 0,
      products_changed: 0,
      products_failed: 1,
      next_cursor: 42,
    },
    {
      stamped_count: 1,
      already_stamped_count: 0,
      unstampable_count: 0,
      products_changed: 1,
      products_failed: 0,
      next_cursor: null,
    },
  );
  fireEvent.click(await openConfirmation());
  await waitFor(() => expect(state.alerts[0]?.status).toBe("warning"));
  expect(state.alerts[0]?.message).toContain("1 PDF in 1 product");
  expect(state.alerts[0]?.message).toContain("1 product didn't update");
});
