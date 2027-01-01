// @vitest-environment happy-dom
import { cleanup, render } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import Api from "$app/pages/Public/Api";

const page = vi.hoisted(() => ({ props: { license_device_limit_enabled: false } }));
vi.mock("@inertiajs/react", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@inertiajs/react")>()),
  usePage: () => page,
}));
vi.mock("$app/components/Developer/Layout", () => ({
  Layout: ({ children }: { children: React.ReactNode }) => <div>{children}</div>,
}));

afterEach(cleanup);

describe("public API documentation", () => {
  it("mounts workflow write endpoints after the read endpoints", () => {
    render(<Api />);

    const workflows = document.getElementById("workflows");
    if (!workflows) throw new Error("Could not find the Workflows API resource");

    expect(
      Array.from(workflows.children)
        .map((child) => child.id)
        .filter(Boolean),
    ).toEqual([
      "get-/workflows",
      "get-/workflows/:id",
      "post-/workflows/:workflow_id/emails",
      "put-/workflows/:workflow_id/emails/:email_id",
    ]);
  });

  it("documents the checkout link endpoint in the section its sidebar entry opens", () => {
    render(<Api />);

    expect(document.querySelector('a[href="#checkout-links"]')?.textContent).toBe("Checkout links");
    const endpoint = document.getElementById("checkout-links")?.querySelector("[id='post-/checkout_links']");
    expect(endpoint?.textContent).toContain("https://api.gumroad.com/v2/checkout_links");
  });

  it("documents license devices only once sellers can limit them", () => {
    const documented = () =>
      ["post-/licenses/verify", "get-/sales/:id"].map((id) => document.getElementById(id)?.textContent ?? "");
    render(<Api />);
    for (const text of documented()) expect(text).not.toContain("device");
    cleanup();

    page.props.license_device_limit_enabled = true;
    render(<Api />);
    const [verify, sale] = documented();
    expect(verify).toContain("device_id (optional)");
    expect(verify).toContain('"error_code": "device_limit_reached"');
    expect(sale).toContain("license_devices (array) — Up to 100 devices");
  });
});
