// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, expect, it, vi } from "vitest";

import { StampAllPdfs } from "$app/components/ProductEdit/ContentTab/StampAllPdfs";

Object.assign(globalThis, { SSR: false });
Object.assign(globalThis, {
  Routes: { stamp_all_pdfs_link_path: (permalink: string) => `/links/${permalink}/stamp_all_pdfs` },
});

const state = vi.hoisted(() => ({
  requests: new Array<{ url: string; method?: string }>(),
  responses: new Array<unknown>(),
  results: new Array<{ message: string; status: string }>(),
  product: { files: new Array<{ id: string; pdf_stamp_enabled: boolean }>() },
}));

vi.mock("$app/utils/request", () => ({
  request: (settings: { url: string; method?: string }) => {
    state.requests.push(settings);
    return Promise.resolve({ ok: true, json: () => Promise.resolve(state.responses.shift()) });
  },
  ResponseError: class ResponseError extends Error {},
}));

vi.mock("$app/components/ProductEdit/state", () => ({
  useProductEditContext: () => ({
    uniquePermalink: "demo",
    updateProduct: (update: (product: typeof state.product) => void) => update(state.product),
  }),
}));

beforeEach(() => {
  state.requests = [];
  state.responses = [];
  state.results = [];
  state.product = {
    files: [
      { id: "on-this-page", pdf_stamp_enabled: false },
      { id: "already-stamped", pdf_stamp_enabled: false },
    ],
  };
});

afterEach(cleanup);

const openConfirmation = async () => {
  render(<StampAllPdfs onResult={(result) => state.results.push(result)} />);
  fireEvent.click(screen.getByRole("button", { name: "Stamp all PDFs" }));
  return screen.findByRole("button", { name: "Yes, stamp all PDFs" });
};

it("posts once and keeps the editor's file state aligned with the server", async () => {
  state.responses.push({
    stamped_count: 2,
    stamped_file_ids: ["on-this-page", "on-another-page"],
    already_stamped_count: 1,
    already_stamped_file_ids: ["already-stamped"],
    unstampable_count: 1,
  });

  fireEvent.click(await openConfirmation());

  await waitFor(() => expect(state.requests).toHaveLength(1));
  expect(state.requests[0]).toMatchObject({ method: "POST", url: "/links/demo/stamp_all_pdfs" });
  await waitFor(() => expect(state.product.files[0]?.pdf_stamp_enabled).toBe(true));
  expect(state.product.files[1]?.pdf_stamp_enabled).toBe(true);
  expect(state.results[0]?.message).toContain("Buyer stamping is now on for 2 PDFs");
  expect(state.results[0]?.message).toContain("1 PDF already known to be unstampable");
});

it("does not write when the seller cancels", async () => {
  await openConfirmation();
  fireEvent.click(screen.getByRole("button", { name: "No, cancel" }));

  expect(state.requests).toHaveLength(0);
  expect(state.product.files[0]?.pdf_stamp_enabled).toBe(false);
});
