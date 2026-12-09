// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { NotificationsPopover } from "$app/components/NotificationsPopover";

vi.mock("$app/components/LoggedInUser", () => ({ useLoggedInUser: () => null }));

const sale = {
  type: "new_sale",
  timestamp: "2026-11-24T18:54:00Z",
  details: {
    price_cents: 1900,
    email: "ada@example.com",
    full_name: "Ada Lovelace",
    product_name: "Figma UI kit",
    product_unique_permalink: "kit",
  },
};
const follower = {
  type: "follower_added",
  timestamp: "2026-11-23T10:00:00Z",
  details: { email: "grace@example.com", name: null },
};

const jsonResponse = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status });

describe("NotificationsPopover", () => {
  let fetchMock: ReturnType<typeof vi.fn<typeof fetch>>;
  const open = () => fireEvent.click(screen.getByRole("button", { name: "Notifications" }));
  const items = () =>
    within(screen.getByRole("dialog", { name: "Notifications" }))
      .queryAllByRole("listitem")
      .map((item) => item.textContent);

  beforeEach(() => {
    vi.stubGlobal("Routes", {
      dashboard_activity_path: () => "/dashboard/activity",
      short_link_path: ({ id }: { id: string }) => `/l/${id}`,
    });
    fetchMock = vi.fn<typeof fetch>(() => Promise.resolve(jsonResponse({ items: [sale, follower] })));
    vi.stubGlobal("fetch", fetchMock);
  });

  afterEach(() => {
    cleanup();
    vi.unstubAllGlobals();
  });

  it("asks for nothing until it is opened", () => {
    render(<NotificationsPopover />);
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("lists the seller's recent sales and followers", async () => {
    render(<NotificationsPopover />);
    open();

    await waitFor(() => expect(items()).toHaveLength(2));
    expect(fetchMock.mock.calls[0]?.[0]).toBe("/dashboard/activity");
    expect(items()[0]).toContain("New sale of Figma UI kit for $19");
    expect(items()[1]).toContain("New follower grace@example.com added");
  });

  it("says so when there is nothing yet", async () => {
    fetchMock.mockResolvedValue(jsonResponse({ items: [] }));
    render(<NotificationsPopover />);
    open();

    await waitFor(() =>
      expect(screen.getByRole("status").textContent).toBe("New sales and followers will show up here."),
    );
    expect(items()).toHaveLength(0);
  });

  it("offers another try when the list cannot be loaded", async () => {
    fetchMock.mockResolvedValueOnce(jsonResponse({}, 500));
    render(<NotificationsPopover />);
    open();

    await waitFor(() => expect(screen.getByRole("status").textContent).toContain("Couldn't load your notifications."));
    fireEvent.click(screen.getByRole("button", { name: "Try again" }));

    await waitFor(() => expect(items()).toHaveLength(2));
    expect(fetchMock).toHaveBeenCalledTimes(2);
  });

  it("takes a row of its own as the trigger in the phone menu", async () => {
    render(
      <NotificationsPopover side="top">
        <span>Notifications</span>
      </NotificationsPopover>,
    );
    open();
    await waitFor(() => expect(items()).toHaveLength(2));
  });
});
