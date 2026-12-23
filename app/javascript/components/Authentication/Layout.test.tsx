// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { Layout } from "$app/components/Authentication/Layout";

vi.mock("$app/components/DomainSettings", () => ({
  useDomains: () => ({ rootDomain: "gumroad.com", scheme: "https" }),
}));

afterEach(cleanup);

const renderLayout = (application?: { iconUrl: string }) =>
  render(
    <Layout
      application={application}
      header={<h1>Connect Test App to Gumroad</h1>}
      headerActions={<a href="/signup">Sign up</a>}
    >
      <form aria-label="Log in" />
    </Layout>,
  );

describe("authentication layout", () => {
  it("shows the full page under Gumroad's logo to someone who came on their own", () => {
    const { container } = renderLayout();

    expect(screen.getByRole("link", { name: "Gumroad" }).getAttribute("href")).toBe("https://gumroad.com");
    expect(container.querySelector("img")?.getAttribute("src")).toContain("background");
    expect(screen.getByRole("form", { name: "Log in" })).not.toBeNull();
  });

  it("shows someone an application sent a card under that application's icon, without the marketing page", () => {
    const { container } = renderLayout({ iconUrl: "https://cdn.example.com/icon.png" });

    const images = [...container.querySelectorAll("img")].map((image) => image.getAttribute("src"));
    expect(images).toEqual(["https://cdn.example.com/icon.png"]);
    expect(screen.queryByRole("link", { name: "Gumroad" })).toBeNull();
    expect(screen.getByRole("heading", { name: "Connect Test App to Gumroad" })).not.toBeNull();
    expect(screen.getByRole("form", { name: "Log in" })).not.toBeNull();
    expect(screen.getByRole("link", { name: "Sign up" })).not.toBeNull();
  });
});
