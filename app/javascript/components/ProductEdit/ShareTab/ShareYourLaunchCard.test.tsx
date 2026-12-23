// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import type { MarketingAction, MarketingChannel } from "$app/data/marketing_actions";
import { ResponseError } from "$app/utils/request";

import { ShareYourLaunchCard } from "$app/components/ProductEdit/ShareTab/ShareYourLaunchCard";

const fetchMarketingRecommendations = vi.fn<(id: string, channel?: string) => Promise<MarketingChannel[]>>();
const startMarketingAction = vi.fn<(id: string, channel: string, previousId: string) => Promise<MarketingChannel>>();
const approveMarketingAction =
  vi.fn<(id: string, actionId: string, token: string, copy?: string) => Promise<MarketingAction>>();
const executeMarketingAction =
  vi.fn<(id: string, actionId: string, token: string) => Promise<{ action: MarketingAction }>>();
const cancelMarketingAction = vi.fn<(id: string, actionId: string) => Promise<MarketingAction>>();
vi.mock("$app/data/marketing_actions", () => ({
  fetchMarketingRecommendations: (id: string, channel?: string) => fetchMarketingRecommendations(id, channel),
  startMarketingAction: (id: string, channel: string, previousId: string) =>
    startMarketingAction(id, channel, previousId),
  approveMarketingAction: (id: string, actionId: string, token: string, copy?: string) =>
    approveMarketingAction(id, actionId, token, copy),
  executeMarketingAction: (id: string, actionId: string, token: string) => executeMarketingAction(id, actionId, token),
  cancelMarketingAction: (id: string, actionId: string) => cancelMarketingAction(id, actionId),
}));
const showAlert = vi.fn<(message: string, status: string) => void>();
vi.mock("$app/components/server-components/Alert", () => ({
  showAlert: (message: string, status: string) => showAlert(message, status),
}));
const save = vi.fn<() => Promise<boolean>>();
vi.mock("$app/components/ProductEdit/state", () => ({ useProductEditContext: () => ({ save }) }));

const action = (overrides: Partial<MarketingAction> = {}): MarketingAction => ({
  id: "act1",
  channel: "x",
  status: "recommended",
  copy: "Gumstein Letters: ten years from the Andes.",
  post_text: "Gumstein Letters: ten years from the Andes.\n\nhttps://gum.co/u/abcd1234",
  link_url: "https://gum.co/u/abcd1234",
  image_url: null,
  confirmation_token: "reviewed",
  external_url: null,
  error_code: null,
  approved_at: null,
  posted_at: null,
  ...overrides,
});

const comingSoon: MarketingChannel[] = [
  { channel: "instagram", label: "Instagram", live: false },
  { channel: "youtube", label: "YouTube", live: false },
  { channel: "tiktok", label: "TikTok", live: false },
];

const emailChannel = (overrides: Partial<MarketingChannel> = {}): MarketingChannel => ({
  channel: "email",
  label: "Email",
  live: true,
  eligible: true,
  blocked_reason: null,
  requirements: { sales_cents_total: 12_000, min_sales_cents_required: 10_000 },
  counts: { customers: 12, followers: 4, affiliates: 0, total: 16 },
  draft: { id: "draft1", subject: "Gumstein Letters", state: "draft", edit_url: "/emails/draft1/edit" },
  action: action({ channel: "email" }),
  ...overrides,
});

const xChannel = (overrides: Partial<MarketingChannel> = {}): MarketingChannel => ({
  channel: "x",
  label: "X",
  live: true,
  connected: true,
  handle: "edgar",
  connect_path: "/settings/social_connections",
  action: action(),
  ...overrides,
});

const instagramChannel = (overrides: Partial<MarketingChannel> = {}): MarketingChannel => ({
  channel: "instagram",
  label: "Instagram",
  live: true,
  connected: true,
  handle: "edgar",
  connect_path: "/settings/social_connections",
  has_image: true,
  action: action({ id: "act-ig", channel: "instagram" }),
  ...overrides,
});

const renderCard = async (channels: MarketingChannel[]) => {
  fetchMarketingRecommendations.mockResolvedValue(channels);
  render(<ShareYourLaunchCard productPermalink="abc" />);
  await screen.findByText("Announce your product");
};

const row = (name: string) => within(screen.getByRole("listitem", { name, hidden: true }));
const write = (name: string, text?: string) => {
  fireEvent.click(row(name).getByRole("button", { name: "Write a post" }));
  if (text) fireEvent.change(screen.getByRole("textbox"), { target: { value: text } });
};

describe("ShareYourLaunchCard", () => {
  const originalLocation = window.location;
  beforeEach(() => {
    vi.clearAllMocks();
    save.mockResolvedValue(true);
    vi.stubGlobal("Routes", { edit_link_path: (id: string) => `/products/${id}/edit` });
    Object.defineProperty(window, "location", { configurable: true, value: { href: "" } });
  });
  afterEach(() => {
    cleanup();
    vi.unstubAllGlobals();
    Object.defineProperty(window, "location", { configurable: true, value: originalLocation });
  });

  it("gives each available channel one row and hides the rest", async () => {
    await renderCard([xChannel(), instagramChannel(), emailChannel(), ...comingSoon.slice(1)]);

    expect(screen.getAllByRole("listitem").map((item) => item.getAttribute("aria-label"))).toEqual([
      "X",
      "Instagram",
      "Email",
    ]);
    expect(row("X").getByText("@edgar")).toBeDefined();
    expect(row("Email").queryByRole("button", { name: "Write a post" })).toBeNull();
  });

  it("offers a connection to a seller who has not connected the channel", async () => {
    await renderCard([xChannel({ connected: false, handle: null })]);

    expect(row("X").getByRole("link", { name: "Connect" }).getAttribute("href")).toBe("/settings/social_connections");
    expect(screen.queryByRole("button", { name: "Write a post" })).toBeNull();
  });

  it("shows the text, account and link in one dialog, then approves and executes", async () => {
    await renderCard([xChannel(), instagramChannel()]);
    approveMarketingAction.mockResolvedValue(
      action({ status: "approved", copy: "Edited copy", confirmation_token: "approved" }),
    );
    executeMarketingAction.mockResolvedValue({
      action: action({ status: "posted", external_url: "https://x.com/edgar/status/1" }),
    });

    write("X", "Edited copy");
    const dialog = screen.getByRole("dialog");
    expect(dialog.textContent).toContain("@edgar");
    expect(dialog.textContent).toContain("https://gum.co/u/abcd1234");
    expect(approveMarketingAction).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Post now" }));

    await waitFor(() => expect(executeMarketingAction).toHaveBeenCalledWith("abc", "act1", "approved"));
    expect(approveMarketingAction).toHaveBeenCalledWith("abc", "act1", "reviewed", "Edited copy");
    expect((await row("X").findByRole("link", { name: "View post" })).getAttribute("href")).toBe(
      "https://x.com/edgar/status/1",
    );
    expect(row("Instagram").getByRole("button", { name: "Write a post" })).toBeDefined();
  });

  it("keeps the edited text of each channel when its dialog is closed", async () => {
    await renderCard([xChannel(), instagramChannel()]);

    write("X", "Edited X draft");
    fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
    write("Instagram");
    expect(screen.getByRole("textbox")).toHaveProperty("value", "Gumstein Letters: ten years from the Andes.");
    fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
    write("X");
    expect(screen.getByRole("textbox")).toHaveProperty("value", "Edited X draft");
    expect(cancelMarketingAction).not.toHaveBeenCalled();
  });

  it("shows the image Instagram will publish", async () => {
    await renderCard([
      instagramChannel({
        action: action({ id: "act-ig", channel: "instagram", image_url: "https://cdn.example.com/cover.jpg" }),
      }),
    ]);
    write("Instagram");

    expect(screen.getByRole("img", { name: "Cover image this post will use" })).toHaveProperty(
      "src",
      "https://cdn.example.com/cover.jpg",
    );
  });

  it("asks for a cover image before Instagram can be posted to", async () => {
    await renderCard([instagramChannel({ has_image: false })]);

    expect(screen.getByText(/Instagram posts need an image/u)).toBeDefined();
    expect(screen.getByRole("button", { name: "Add a cover" })).toBeDefined();
    expect(screen.queryByRole("button", { name: "Write a post" })).toBeNull();
  });

  it("closes a refused review and shows the server's current state", async () => {
    await renderCard([instagramChannel()]);
    approveMarketingAction.mockRejectedValue(new ResponseError("The post changed. Review it and confirm again."));
    fetchMarketingRecommendations.mockResolvedValue([instagramChannel({ handle: "new_account" })]);
    write("Instagram");
    fireEvent.click(screen.getByRole("button", { name: "Post now" }));

    expect(await screen.findByText("@new_account")).toBeDefined();
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
    expect(executeMarketingAction).not.toHaveBeenCalled();
    expect(showAlert).toHaveBeenCalledWith("The post changed. Review it and confirm again.", "error");
  });

  it.each([
    ["X", xChannel({ action: action({ status: "approved", error_code: "x_write_permission_missing" }) })],
    [
      "Instagram",
      instagramChannel({
        action: action({
          channel: "instagram",
          status: "approved",
          error_code: "instagram_publish_permission_missing",
        }),
      }),
    ],
    ["Instagram", instagramChannel({ connected: false })],
  ])("asks for a reconnect when the %s connection cannot post", async (name, channel) => {
    await renderCard([channel]);

    expect(row(name).getByText(/isn't letting Gumroad post from @edgar/u)).toBeDefined();
    expect(row(name).getByRole("link", { name: "Reconnect" })).toBeDefined();
    expect(screen.queryByRole("button", { name: "Write a post" })).toBeNull();
  });

  it.each([
    ["x_credits_depleted", "Gumroad can't post to X for you right now. You can post directly on X."],
    ["x_rejected", "X didn't accept this post."],
  ])("explains %s without guessing that the seller repeated a post", async (errorCode, message) => {
    await renderCard([xChannel({ action: action({ status: "failed", error_code: errorCode }) })]);

    expect(row("X").getByText(`Nothing was posted. ${message}`)).toBeDefined();
  });

  it("offers a status check while a post is in flight", async () => {
    await renderCard([instagramChannel({ action: action({ channel: "instagram", status: "queued" }) })]);

    expect(screen.getByText(/Posting from @edgar/u)).toBeDefined();
    expect(screen.queryByRole("button", { name: "Write a post" })).toBeNull();

    fetchMarketingRecommendations.mockResolvedValue([
      instagramChannel({ action: action({ channel: "instagram", status: "posted" }) }),
    ]);
    fireEvent.click(screen.getByRole("button", { name: "Check again" }));
    expect(await screen.findByText("Posted from @edgar")).toBeDefined();
    expect(fetchMarketingRecommendations).toHaveBeenLastCalledWith("abc", "instagram");
  });

  it.each([
    ["posted", null, "Post again", /Posted from @edgar/u],
    ["failed", "instagram_post_result_unknown", "Post again", /Check your Instagram account before you post again/u],
    ["failed", "instagram_unavailable", "Try again", /Nothing was posted. Instagram didn't respond/u],
  ] as const)("starts another post after %s %s only once it is confirmed", async (status, errorCode, label, result) => {
    await renderCard([instagramChannel({ action: action({ channel: "instagram", status, error_code: errorCode }) })]);
    fireEvent.click(screen.getByRole("button", { name: label }));
    fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
    expect(screen.getByText(result)).toBeDefined();
    expect(startMarketingAction).not.toHaveBeenCalled();

    const next = action({ id: "next", channel: "instagram", confirmation_token: "next-token" });
    startMarketingAction.mockResolvedValue(instagramChannel({ action: next }));
    approveMarketingAction.mockResolvedValue({ ...next, status: "approved" });
    executeMarketingAction.mockResolvedValue({ action: { ...next, status: "posted" } });
    fireEvent.click(screen.getByRole("button", { name: label }));
    fireEvent.click(screen.getByRole("button", { name: "Post now" }));

    await waitFor(() => expect(executeMarketingAction).toHaveBeenCalledWith("abc", "next", "next-token"));
    expect(startMarketingAction).toHaveBeenCalledTimes(1);
    expect(startMarketingAction).toHaveBeenCalledWith("abc", "instagram", "act1");
  });

  it("does not send another post when its image or account differs from the reviewed one", async () => {
    const posted = instagramChannel({ action: action({ channel: "instagram", status: "posted" }) });
    await renderCard([posted]);
    startMarketingAction.mockResolvedValue(
      instagramChannel({ handle: "someone_else", action: action({ id: "next", channel: "instagram" }) }),
    );
    cancelMarketingAction.mockResolvedValue(action({ id: "next", status: "cancelled" }));
    fireEvent.click(screen.getByRole("button", { name: "Post again" }));
    fireEvent.click(screen.getByRole("button", { name: "Post now" }));

    await waitFor(() => expect(cancelMarketingAction).toHaveBeenCalledWith("abc", "next"));
    expect(approveMarketingAction).not.toHaveBeenCalled();
    expect(await screen.findByText("Posted from @edgar")).toBeDefined();
    expect(showAlert).toHaveBeenCalledWith("The post changed. Review it and confirm again.", "error");
  });

  it("shows the newer post when another tab has already posted", async () => {
    await renderCard([
      instagramChannel({
        action: action({ channel: "instagram", status: "failed", error_code: "instagram_unavailable" }),
      }),
    ]);
    startMarketingAction.mockRejectedValue(new ResponseError("There is a newer post on this channel."));
    fetchMarketingRecommendations.mockResolvedValue([
      instagramChannel({ action: action({ id: "newer", channel: "instagram", status: "posted" }) }),
    ]);
    fireEvent.click(screen.getByRole("button", { name: "Try again" }));
    fireEvent.click(screen.getByRole("button", { name: "Post now" }));

    expect(await screen.findByText("Posted from @edgar")).toBeDefined();
    expect(approveMarketingAction).not.toHaveBeenCalled();
    expect(cancelMarketingAction).not.toHaveBeenCalled();
  });

  it("keeps the finished post visible when the channel can no longer post", async () => {
    await renderCard([
      instagramChannel({
        connected: false,
        handle: null,
        action: action({ channel: "instagram", status: "posted", external_url: "https://www.instagram.com/p/abc/" }),
      }),
    ]);

    expect(screen.getByRole("link", { name: "View post" })).toBeDefined();
    expect(screen.getByRole("link", { name: "Connect" })).toBeDefined();
    expect(screen.queryByRole("button", { name: "Post again" })).toBeNull();
    expect(screen.queryByText(/null/u)).toBeNull();
  });

  it("does not restore another product's channels or drafts after a late response", async () => {
    let finishFirst: ((channels: MarketingChannel[]) => void) | undefined;
    fetchMarketingRecommendations.mockReturnValueOnce(
      new Promise((resolve) => {
        finishFirst = resolve;
      }),
    );
    const { rerender } = render(<ShareYourLaunchCard productPermalink="first" />);
    fetchMarketingRecommendations.mockResolvedValueOnce([xChannel({ handle: "second" })]);
    rerender(<ShareYourLaunchCard productPermalink="second" />);
    await screen.findByText("@second");
    await act(() => Promise.resolve(finishFirst?.([xChannel()])));
    expect(screen.getByText("@second")).toBeDefined();
  });

  it("renders nothing when the endpoint returns no channels", async () => {
    fetchMarketingRecommendations.mockResolvedValue([]);
    const { container } = render(<ShareYourLaunchCard productPermalink="abc" />);
    await waitFor(() => expect(fetchMarketingRecommendations).toHaveBeenCalled());
    expect(container.textContent).toBe("");
  });

  it("shows the drafted launch email with what it reaches and a link to the draft", async () => {
    await renderCard([xChannel(), ...comingSoon, emailChannel()]);

    expect(
      screen.getByText(
        /Launch email drafted for 16 people \(12 past customers, 4 followers\) in the draft's saved audience\./u,
      ),
    ).toBeDefined();
    expect(screen.queryByText(/We drafted an email/u)).toBeNull();
    expect(screen.queryByText(/excluding buyers of this product/u)).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Review the draft" }));
    await waitFor(() => expect(window.location.href).toBe("/emails/draft1/edit"));
    expect(save).toHaveBeenCalledTimes(1);
  });

  it("names affiliates in the draft summary only when the audience has any", async () => {
    await renderCard([emailChannel({ counts: { customers: 2, followers: 1, affiliates: 3, total: 6 } })]);

    expect(
      screen.getByText(
        /Launch email drafted for 6 people \(2 past customers, 1 follower, 3 affiliates\) in the draft's saved audience\./u,
      ),
    ).toBeDefined();
  });

  it("does not claim a purchase exclusion when the draft audience can be retargeted", async () => {
    await renderCard([emailChannel({ counts: { customers: 2, followers: 0, affiliates: 0, total: 2 } })]);

    expect(screen.getByText(/in the draft's saved audience/u)).toBeDefined();
    expect(screen.queryByText(/haven't bought/u)).toBeNull();
  });

  it("uses neutral audience copy when counts are unavailable", async () => {
    const channel = emailChannel();
    delete channel.counts;
    await renderCard([channel]);

    expect(screen.getByText("Launch email drafted for your saved audience.")).toBeDefined();
    expect(screen.queryByText(/haven't bought/u)).toBeNull();
  });

  it("withholds a behavior-filtered draft's counts below the floor", async () => {
    await renderCard([emailChannel({ counts: { customers: null, followers: null, affiliates: null, total: null } })]);

    expect(
      screen.getByText("Launch email drafted for the draft's saved audience. The count is hidden for privacy."),
    ).toBeDefined();
  });

  it("drops the segment breakdown when only a segment count is withheld", async () => {
    await renderCard([emailChannel({ counts: { customers: 7, followers: null, affiliates: null, total: 7 } })]);

    expect(screen.getByText("Launch email drafted for 7 people in the draft's saved audience.")).toBeDefined();
  });

  it("shows the gate reason instead of a draft for a seller who cannot email yet", async () => {
    await renderCard([
      xChannel(),
      emailChannel({
        eligible: false,
        draft: null,
        blocked_reason: "You can email your customers once you've made at least $100 in sales and received a payout.",
        requirements: { sales_cents_total: 4_000, min_sales_cents_required: 10_000 },
      }),
    ]);

    expect(
      screen.getByText(
        /You can email your customers once you've made at least \$100 in sales and received a payout\. You're at \$40 of \$100 in sales\./u,
      ),
    ).toBeDefined();
    expect(screen.queryByRole("button", { name: "Review the draft" })).toBeNull();
  });

  it("labels a launch email the seller has already scheduled", async () => {
    await renderCard([
      emailChannel({
        draft: { id: "draft1", subject: "Gumstein Letters", state: "scheduled", edit_url: "/emails/draft1/edit" },
      }),
    ]);

    expect(screen.getByText(/Your launch email about Gumstein Letters is scheduled/u)).toBeDefined();
    expect(screen.queryByText(/Nothing is sent until you send it/u)).toBeNull();
    expect(screen.queryByText(/unique recipients/u)).toBeNull();
    expect(screen.getByRole("button", { name: "Open in Emails" })).toBeDefined();
  });

  it("acknowledges a submitted email without presenting today's audience as delivered recipients", async () => {
    await renderCard([
      emailChannel({
        draft: { id: "draft1", subject: "Gumstein Letters", state: "sent", edit_url: "/emails/draft1/edit" },
      }),
    ]);

    expect(screen.getByText(/Email processing is complete for Gumstein Letters\./u)).toBeDefined();
    expect(screen.getByText(/Check delivery details in Emails/u)).toBeDefined();
    expect(screen.queryByText(/Nothing is sent until you send it/u)).toBeNull();
    expect(screen.queryByText(/unique recipients/u)).toBeNull();
    expect(screen.getByRole("button", { name: "Open in Emails" })).toBeDefined();
  });

  it("says the deleted launch email will not be rebuilt", async () => {
    await renderCard([xChannel(), emailChannel({ declined: true, draft: null })]);

    expect(screen.getByText(/You deleted the launch email for this product/u)).toBeDefined();
    expect(screen.queryByText(/We couldn't prepare the draft/u)).toBeNull();
  });
  it.each([
    ["published", "Your launch post about Gumstein Letters is published."],
    ["sending", "Your launch email about Gumstein Letters is being processed."],
    ["waiting", "Your launch email about Gumstein Letters is waiting to be processed."],
    ["incomplete", "Your launch email about Gumstein Letters has not finished processing."],
    ["expired", "Your launch email about Gumstein Letters never got a turn under your daily limit for large emails."],
    ["abandoned", "A problem on our side stopped your launch email about Gumstein Letters before it reached anyone."],
    ["stopped", "Your launch email about Gumstein Letters was stopped because this newsletter was retired."],
    [
      "too_few_recipients",
      "Your launch email about Gumstein Letters wasn't sent because fewer than 5 customers matched its filters.",
    ],
  ] as const)("shows truthful %s email state", async (state, summary) => {
    await renderCard([
      emailChannel({ draft: { id: "draft1", subject: "Gumstein Letters", state, edit_url: "/emails/draft1/edit" } }),
    ]);
    expect(screen.getByText(summary, { exact: false })).toBeDefined();
    expect(screen.queryByText("Sent")).toBeNull();
    expect(screen.queryByText(/delivered|inbox/u)).toBeNull();
    expect(screen.getByRole("button", { name: "Open in Emails" })).toBeDefined();
  });

  it("stays in the editor when saving the product fails", async () => {
    save.mockResolvedValue(false);
    await renderCard([emailChannel()]);

    fireEvent.click(screen.getByRole("button", { name: "Review the draft" }));

    await waitFor(() => expect(save).toHaveBeenCalledTimes(1));
    expect(window.location.href).toBe("");
    expect(screen.getByRole("button", { name: "Review the draft" })).toHaveProperty("disabled", false);
  });
});
