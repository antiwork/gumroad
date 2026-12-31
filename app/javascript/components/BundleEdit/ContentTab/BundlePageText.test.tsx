// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { type RichContent } from "$app/parsers/richContent";

import { BundlePageText } from "$app/components/BundleEdit/ContentTab/BundlePageText";
import { DomainSettingsProvider } from "$app/components/DomainSettings";
import { showAlert } from "$app/components/server-components/Alert";

vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));
vi.mock("$app/components/Modal", () => ({
  Modal: ({ children, footer }: { children: React.ReactNode; footer?: React.ReactNode }) => (
    <div role="dialog">
      {children}
      {footer}
    </div>
  ),
}));

const onRemoved = vi.fn();
const fetchMock = vi.fn<typeof fetch>();

const listOf = (node: RichContent): RichContent => ({
  type: "doc",
  content: [{ type: "bulletList", content: [{ type: "listItem", content: [node] }] }],
});
const greeting = listOf({ type: "paragraph", content: [{ type: "text", text: "Print at 300 dpi." }] });

const renderText = (text: RichContent) =>
  render(
    <DomainSettingsProvider
      value={{
        scheme: "https",
        appDomain: "gumroad.com",
        rootDomain: "gumroad.com",
        shortDomain: "gum.co",
        discoverDomain: "gumroad.com",
        thirdPartyAnalyticsDomain: "example.com",
        apiDomain: "api.gumroad.com",
      }}
    >
      <BundlePageText bundleId="bundle-id" text={text} onRemoved={onRemoved} />
    </DomainSettingsProvider>,
  );

const click = (name: string) => fireEvent.click(screen.getByRole("button", { name }));

describe("BundlePageText", () => {
  beforeEach(() => {
    vi.resetAllMocks();
    fetchMock.mockImplementation(() => Promise.resolve(Response.json({ success: true })));
    vi.stubGlobal("fetch", fetchMock);
    vi.stubGlobal("SSR", false);
    vi.stubGlobal("Routes", { remove_text_bundle_content_path: (id: string) => `/bundles/${id}/content/remove_text` });
  });

  afterEach(() => {
    cleanup();
    vi.unstubAllGlobals();
  });

  it("removes the text only after the seller confirms", async () => {
    renderText(greeting);
    expect(await screen.findByText("Print at 300 dpi.")).toBeDefined();

    click("Remove text");
    expect(screen.getByRole("dialog").textContent).toContain(
      "Buyers will no longer see it. You can't undo this. Your files and products will stay in the bundle.",
    );
    click("Cancel");
    expect(screen.queryByRole("dialog")).toBeNull();
    expect(fetchMock).not.toHaveBeenCalled();

    click("Remove text");
    click("Remove");
    expect(screen.getByRole("button", { name: "Removing..." }).hasAttribute("disabled")).toBe(true);

    await waitFor(() => expect(onRemoved).toHaveBeenCalledTimes(1));
    expect(fetchMock.mock.calls).toEqual([
      ["/bundles/bundle-id/content/remove_text", expect.objectContaining({ method: "POST" })],
    ]);
    expect(vi.mocked(showAlert).mock.calls).toEqual([["Text removed.", "success"]]);
  });

  it("keeps the text when the server can't confirm the removal", async () => {
    fetchMock.mockImplementation(() => Promise.resolve(new Response("", { status: 500 })));
    renderText(greeting);

    click("Remove text");
    click("Remove");

    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
    expect(vi.mocked(showAlert).mock.calls).toEqual([
      ["We couldn't confirm the text was removed. Refresh the page to check.", "error"],
    ]);
    expect(onRemoved).not.toHaveBeenCalled();
    expect(screen.getByText("Print at 300 dpi.")).toBeDefined();
  });

  it("says that removing a license key block stops new keys", () => {
    renderText(listOf({ type: "licenseKey" }));

    click("Remove text");

    expect(screen.getByRole("dialog").textContent).toContain("new buyers will not get a license key.");
  });

  it("doesn't let the seller fill in a form field meant for buyers", async () => {
    renderText({ type: "doc", content: [{ type: "shortAnswer", attrs: { id: "field", label: "Your name" } }] });

    expect((await screen.findByLabelText("Your name")).closest("fieldset[disabled]")).not.toBeNull();
  });
});
