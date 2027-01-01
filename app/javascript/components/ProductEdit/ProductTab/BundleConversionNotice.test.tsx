// @vitest-environment happy-dom
import { router } from "@inertiajs/react";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeAll, expect, it, vi } from "vitest";

import { cast } from "$app/utils/cast";

import { BundleConversionNotice } from "$app/components/ProductEdit/ProductTab/BundleConversionNotice";
import { type Product } from "$app/components/ProductEdit/state";

const state = vi.hoisted(() => ({ name: "My bundle" }));

vi.mock("$app/components/ProductEdit/state", async (importOriginal) => ({
  ...(await importOriginal<typeof import("$app/components/ProductEdit/state")>()),
  useProductEditContext: () => ({
    product: cast<Product>({ name: state.name, native_type: "digital", variants: [] }),
    id: "bundle-id",
  }),
}));

beforeAll(() => {
  vi.stubGlobal("Routes", {
    edit_bundle_content_path: (id: string) => `/bundles/${id}/content/edit`,
  });
});

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  state.name = "My bundle";
});

it("navigates to the bundle content page with Inertia when the seller confirms", () => {
  const visit = vi.spyOn(router, "visit").mockImplementation(() => {});

  render(<BundleConversionNotice />);

  fireEvent.click(screen.getByRole("button", { name: "Switch to bundle" }));

  const link = screen.getByRole("link", { name: "Yes, let's select the products" });
  expect(link.getAttribute("href")).toBe("/bundles/bundle-id/content/edit");

  fireEvent.click(link);

  expect(visit).toHaveBeenCalledTimes(1);
  expect(visit.mock.calls[0]?.[0]).toBe("/bundles/bundle-id/content/edit");
});

it("shows nothing for a product whose name is not about bundles", () => {
  state.name = "My course";

  render(<BundleConversionNotice />);

  expect(screen.queryByRole("status")).toBeNull();
});
