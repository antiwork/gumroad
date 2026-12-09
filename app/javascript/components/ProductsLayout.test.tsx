// @vitest-environment happy-dom
import { renderHook } from "@testing-library/react";
import * as React from "react";
import { describe, expect, it } from "vitest";

import { PageSearchProvider } from "$app/components/PageSearch";
import { useTableCaption } from "$app/components/ProductsLayout";

const withSearchBar = ({ children }: { children: React.ReactNode }) => (
  <PageSearchProvider>{children}</PageSearchProvider>
);

describe("useTableCaption", () => {
  it("names the list when the dashboard search bar replaces the page's tabs", () => {
    const caption = (...args: Parameters<typeof useTableCaption>) =>
      renderHook(() => useTableCaption(...args), { wrapper: withSearchBar }).result.current;

    expect(caption("archived", "products")).toBe("Archived products");
    expect(caption("collabs", "memberships")).toBe("Collab memberships");
    expect(caption("affiliated", "products")).toBe("Affiliated products");
    expect(caption("products", "memberships")).toBe("Memberships");
  });

  it("keeps the plain caption beside the page's tabs", () => {
    expect(renderHook(() => useTableCaption("archived", "products")).result.current).toBe("Products");
  });
});
