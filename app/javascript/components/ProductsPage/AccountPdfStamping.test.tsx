// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, expect, it, vi } from "vitest";

import { AccountPdfStamping } from "$app/components/ProductsPage/AccountPdfStamping";

Object.assign(globalThis, { SSR: false, Routes: { products_pdf_stamping_path: () => "/products/pdf_stamping" } });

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
  fireEvent.click(screen.getByRole("button", { name: "Stamp PDFs in all products" }));
  return screen.findByRole("button", { name: "Yes, stamp all PDFs" });
};

it("follows the server cursor and reports counts from every product page", async () => {
  state.responses.push(
    { stamped_count: 2, already_stamped_count: 1, unstampable_count: 1, products_changed: 1, next_cursor: 42 },
    { stamped_count: 1, already_stamped_count: 2, unstampable_count: 0, products_changed: 1, next_cursor: null },
  );

  fireEvent.click(await openConfirmation());

  await waitFor(() => expect(state.requests).toHaveLength(2));
  expect(state.requests).toEqual([
    { method: "POST", url: "/products/pdf_stamping", accept: "json", data: {} },
    { method: "POST", url: "/products/pdf_stamping", accept: "json", data: { cursor: 42 } },
  ]);
  await waitFor(() => expect(state.alerts).toHaveLength(1));
  expect(state.alerts[0]?.message).toContain("3 PDFs across 2 products");
  expect(state.alerts[0]?.message).toContain("3 PDFs were already on; 1 known unstampable");
});

it("does not change anything when the seller cancels", async () => {
  await openConfirmation();
  fireEvent.click(screen.getByRole("button", { name: "No, cancel" }));

  expect(state.requests).toHaveLength(0);
});
