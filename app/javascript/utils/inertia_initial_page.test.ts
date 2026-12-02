// @vitest-environment happy-dom
import { afterEach, describe, expect, it, vi } from "vitest";

import { alignInitialPageUrl, initialPageForAddressBar } from "./inertia_initial_page";

const TOKEN_URL = "/l/proofp?reset_password_token=SECRET&ref=a";

function setAddressBar(path: string) {
  window.history.replaceState(null, "", path);
}

describe("alignInitialPageUrl", () => {
  afterEach(() => {
    document.body.innerHTML = "";
    setAddressBar("/");
  });

  it("gives Inertia the cleaned address bar URL, so its first page set replaces instead of pushing the secret back", () => {
    setAddressBar("/l/proofp?ref=a");
    expect(alignInitialPageUrl({ url: TOKEN_URL, component: "Products/Show" })).toEqual({
      url: "/l/proofp?ref=a",
      component: "Products/Show",
    });
  });

  it("keeps the page when the address bar still holds the same URL (tag off or cleanup failed)", () => {
    setAddressBar(TOKEN_URL);
    const page = { url: TOKEN_URL };
    expect(alignInitialPageUrl(page)).toBe(page);
  });

  it("keeps the page when the URLs differ for another reason", () => {
    setAddressBar("/other?ref=a");
    const page = { url: TOKEN_URL };
    expect(alignInitialPageUrl(page)).toBe(page);
  });

  it("ignores the hash", () => {
    setAddressBar("/l/proofp?ref=a#reviews");
    expect(alignInitialPageUrl({ url: TOKEN_URL }).url).toBe("/l/proofp?ref=a");
  });
});

describe("initialPageForAddressBar", () => {
  afterEach(() => {
    document.body.innerHTML = "";
    setAddressBar("/");
  });

  it("reads data-page from the root element and aligns its url", () => {
    setAddressBar("/l/proofp?ref=a");
    const root = document.createElement("div");
    root.id = "app";
    root.dataset.page = JSON.stringify({ url: TOKEN_URL, component: "Products/Show" });
    document.body.append(root);
    expect(initialPageForAddressBar()).toEqual({ url: "/l/proofp?ref=a", component: "Products/Show" });
  });

  it("reads the JSON script element", () => {
    setAddressBar("/l/proofp?ref=a");
    document.body.innerHTML = `<script data-page="app" type="application/json">${JSON.stringify({ url: TOKEN_URL })}</script>`;
    expect(initialPageForAddressBar()).toEqual({ url: "/l/proofp?ref=a" });
  });

  it("cleans the address bar first when the tag will run, whatever entry ran first, so the first page set cannot push the secret back", () => {
    document.head.innerHTML = '<meta property="gr:google_analytics:enabled" content="true">';
    setAddressBar(TOKEN_URL);
    document.body.innerHTML = `<div id="app" data-page='${JSON.stringify({ url: TOKEN_URL })}'></div>`;
    const pushState = vi.spyOn(window.history, "pushState");
    expect(initialPageForAddressBar()).toEqual({ url: "/l/proofp?ref=a" });
    expect(window.location.search).toBe("?ref=a");
    expect(pushState).not.toHaveBeenCalled();
    document.head.innerHTML = "";
  });

  it("leaves the address bar and page alone when the tag will not run", () => {
    setAddressBar(TOKEN_URL);
    document.body.innerHTML = `<div id="app" data-page='${JSON.stringify({ url: TOKEN_URL })}'></div>`;
    expect(initialPageForAddressBar()).toEqual({ url: TOKEN_URL });
    expect(window.location.search).toContain("reset_password_token=SECRET");
  });

  it("returns undefined when there is no page or it is not JSON, so Inertia reads it itself", () => {
    expect(initialPageForAddressBar()).toBeUndefined();
    document.body.innerHTML = '<div id="app" data-page="{oops"></div>';
    expect(initialPageForAddressBar()).toBeUndefined();
  });
});
