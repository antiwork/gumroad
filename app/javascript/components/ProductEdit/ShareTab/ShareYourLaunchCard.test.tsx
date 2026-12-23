// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import type { MarketingAction, MarketingChannel } from "$app/data/marketing_actions";
import { ResponseError } from "$app/utils/request";

import { ShareYourLaunchCard } from "$app/components/ProductEdit/ShareTab/ShareYourLaunchCard";

const fetchMarketingRecommendations = vi.fn<(id: string, channel?: string) => Promise<MarketingChannel[]>>();
const startMarketingAction = vi.fn<(id: string, channel: string) => Promise<MarketingChannel>>();
const approveMarketingAction =
  vi.fn<(id: string, actionId: string, token: string, copy?: string) => Promise<MarketingAction>>();
const executeMarketingAction =
  vi.fn<
    (
      id: string,
      actionId: string,
      token: string,
    ) => Promise<{ action: MarketingAction; intent_url: string; connect_path: string }>
  >();
const cancelMarketingAction = vi.fn<(id: string, actionId: string) => Promise<MarketingAction>>();
vi.mock("$app/data/marketing_actions", () => ({
  fetchMarketingRecommendations: (id: string, channel?: string) => fetchMarketingRecommendations(id, channel),
  startMarketingAction: (id: string, channel: string) => startMarketingAction(id, channel),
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
  intent_url: "https://twitter.com/intent/tweet?text=hi",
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
  await screen.findByText("Share your launch");
};

describe("ShareYourLaunchCard", () => {
  const originalLocation = window.location;
  beforeEach(() => {
    vi.clearAllMocks();
    save.mockResolvedValue(true);
    Object.defineProperty(window, "location", { configurable: true, value: { href: "" } });
  });
  afterEach(() => {
    cleanup();
    Object.defineProperty(window, "location", { configurable: true, value: originalLocation });
  });

  it("keeps the email draft outside the posting selector while switching social destinations", async () => {
    await renderCard([
      xChannel(),
      xChannel({ channel: "instagram", label: "Instagram", action: action({ id: "ig1", channel: "instagram" }) }),
      emailChannel(),
    ]);

    expect(screen.getByRole("button", { name: "Review the draft" })).toBeDefined();
    expect(screen.queryByRole("radio", { name: "Email" })).toBeNull();
    expect(screen.queryByRole("button", { name: "Post on Email" })).toBeNull();
    fireEvent.change(screen.getByLabelText("Post text"), { target: { value: "Edited X draft" } });
    fireEvent.click(screen.getByRole("radio", { name: "Instagram" }));
    expect(screen.getByRole("button", { name: "Review the draft" })).toBeDefined();
    fireEvent.click(screen.getByRole("radio", { name: "X" }));
    expect(screen.getByLabelText("Post text")).toHaveProperty("value", "Edited X draft");
    expect(approveMarketingAction).not.toHaveBeenCalled();
    expect(executeMarketingAction).not.toHaveBeenCalled();
  });

  it("shows only available posting channels", async () => {
    await renderCard([xChannel(), ...comingSoon]);

    expect(screen.getByText("Posting as @edgar")).toBeDefined();
    expect(screen.getByRole("button", { name: "Post on X" })).not.toHaveProperty("disabled", true);
    expect(screen.queryByText("Coming soon")).toBeNull();
    for (const label of ["Instagram", "YouTube", "TikTok"]) {
      expect(screen.queryByRole("button", { name: `Post on ${label}` })).toBeNull();
    }
  });

  it("offers manual sharing and a separate account connection when X is disconnected", async () => {
    await renderCard([xChannel({ connected: false, handle: null }), ...comingSoon]);

    expect(screen.getByRole("link", { name: "Connect X for direct posting" })).toHaveProperty(
      "href",
      expect.stringContaining("/settings/social_connections"),
    );
    expect(screen.getByRole("link", { name: "Continue on X" })).toBeDefined();
    expect(screen.queryByRole("button", { name: "Post on X" })).toBeNull();
    fireEvent.change(screen.getByLabelText("Post text"), { target: { value: "Edited launch text" } });
    expect(screen.getByRole("link", { name: "Continue on X" }).getAttribute("href")).toContain(
      "Edited%20launch%20text",
    );
  });

  it("asks for explicit confirmation showing the exact text, account and link, then approves and executes", async () => {
    await renderCard([xChannel()]);
    approveMarketingAction.mockResolvedValue(
      action({ status: "approved", copy: "Edited copy", confirmation_token: "approved" }),
    );
    executeMarketingAction.mockResolvedValue({
      action: action({ status: "posted", external_url: "https://x.com/edgar/status/1" }),
      intent_url: "https://twitter.com/intent/tweet?text=hi",
      connect_path: "/settings/social_connections",
    });

    fireEvent.change(screen.getByLabelText("Post text"), { target: { value: "Edited copy" } });
    fireEvent.click(screen.getByRole("button", { name: "Post on X" }));

    expect(executeMarketingAction).not.toHaveBeenCalled();
    const dialog = await screen.findByRole("dialog");
    expect(dialog.textContent).toContain("@edgar");
    expect(dialog.textContent).toContain("Edited copy");
    expect(dialog.textContent).toContain("https://gum.co/u/abcd1234");

    act(() => {
      fireEvent.click(screen.getByRole("button", { name: "Post now" }));
    });

    await waitFor(() => expect(executeMarketingAction).toHaveBeenCalledWith("abc", "act1", "approved"));
    expect(approveMarketingAction).toHaveBeenCalledWith("abc", "act1", "reviewed", "Edited copy");
    expect(screen.getByRole("link", { name: "View post on X" })).toHaveProperty("href", "https://x.com/edgar/status/1");
    expect(screen.queryByRole("button", { name: "Post on X" })).toBeNull();
  });

  it("keeps the intent share and Reconnect X on a saved action that cannot write", async () => {
    await renderCard([xChannel({ action: action({ status: "approved", error_code: "x_write_permission_missing" }) })]);

    expect(screen.getByText(/only allows reading/u)).toBeDefined();
    expect(screen.getByText(/I trust this app/u)).toBeDefined();
    expect(screen.getByRole("link", { name: "Share on X" })).toBeDefined();
    expect(screen.getByRole("link", { name: "Reconnect X" })).toBeDefined();
    expect(screen.getByRole("button", { name: "Post on X" })).toHaveProperty("disabled", true);
  });

  it("re-enables Post on X once the read-only reason is cleared", async () => {
    await renderCard([xChannel({ action: action({ status: "approved" }) })]);

    expect(screen.getByRole("button", { name: "Post on X" })).toHaveProperty("disabled", false);
  });

  it("tells the seller to check X when a post's result is unknown", async () => {
    await renderCard([xChannel({ action: action({ status: "failed", error_code: "x_post_result_unknown" }) })]);

    expect(screen.getByText(/couldn't confirm whether this post went through/u)).toBeDefined();
    expect(screen.getByRole("link", { name: "Share on X" })).toBeDefined();
    expect(screen.queryByRole("button", { name: "Post on X" })).toBeNull();
  });

  it("offers Instagram as a destination and posts to it after confirmation", async () => {
    const approved = action({ id: "act-ig", channel: "instagram", status: "approved" });
    approveMarketingAction.mockResolvedValue(approved);
    executeMarketingAction.mockResolvedValue({
      action: { ...approved, status: "posted", external_url: "https://www.instagram.com/p/abc/" },
      intent_url: "",
      connect_path: "/settings/social_connections",
    });
    await renderCard([instagramChannel()]);

    expect(screen.getByText(/cover image and link are added automatically/u)).toBeDefined();
    fireEvent.click(screen.getByRole("button", { name: "Post on Instagram" }));
    fireEvent.click(screen.getByRole("button", { name: "Post now" }));

    await waitFor(() => expect(executeMarketingAction).toHaveBeenCalledWith("abc", "act-ig", "reviewed"));
    expect(await screen.findByRole("link", { name: "View post on Instagram" })).toBeDefined();
  });

  it("asks for a cover image before Instagram can be posted to", async () => {
    await renderCard([instagramChannel({ has_image: false })]);

    expect(screen.getByText(/Instagram posts need an image/u)).toBeDefined();
    expect(screen.getByRole("button", { name: "Post on Instagram" })).toHaveProperty("disabled", true);
  });

  it("asks a seller whose Instagram connection cannot post to reconnect", async () => {
    await renderCard([instagramChannel({ connected: false })]);

    expect(screen.getByRole("link", { name: "Reconnect Instagram and allow posting" })).toBeDefined();
    expect(screen.queryByRole("button", { name: "Post on Instagram" })).toBeNull();
    expect(screen.queryByRole("link", { name: "Continue on X" })).toBeNull();
  });

  it("offers a first connection to a seller who has not connected Instagram", async () => {
    await renderCard([instagramChannel({ connected: false, handle: null })]);

    expect(screen.getByRole("link", { name: "Connect Instagram for direct posting" })).toBeDefined();
  });

  it("tells the seller to check Instagram when a post's result is unknown", async () => {
    await renderCard([
      instagramChannel({
        action: action({ channel: "instagram", status: "failed", error_code: "instagram_post_result_unknown" }),
      }),
    ]);

    expect(screen.getByText(/Check your Instagram account before posting again/u)).toBeDefined();
    expect(screen.queryByRole("link", { name: "Share on X" })).toBeNull();
  });

  it("shows the image Instagram will publish in the review", async () => {
    await renderCard([
      instagramChannel({
        action: action({ id: "act-ig", channel: "instagram", image_url: "https://cdn.example.com/cover.jpg" }),
      }),
    ]);
    fireEvent.click(screen.getByRole("button", { name: "Post on Instagram" }));

    expect(screen.getByRole("img", { name: "Cover image this post will use" })).toHaveProperty(
      "src",
      "https://cdn.example.com/cover.jpg",
    );
  });

  it("closes a refused review and shows the server's current state", async () => {
    await renderCard([instagramChannel()]);
    approveMarketingAction.mockRejectedValue(new ResponseError("The post changed. Review it and confirm again."));
    fetchMarketingRecommendations.mockResolvedValue([instagramChannel({ handle: "new_account" })]);
    fireEvent.click(screen.getByRole("button", { name: "Post on Instagram" }));
    fireEvent.click(screen.getByRole("button", { name: "Post now" }));

    expect(await screen.findByText("Posting as @new_account")).toBeDefined();
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
    expect(executeMarketingAction).not.toHaveBeenCalled();
    expect(showAlert).toHaveBeenCalledWith("The post changed. Review it and confirm again.", "error");
  });

  it("asks for a reconnect when Instagram revoked a stored connection", async () => {
    await renderCard([
      instagramChannel({
        action: action({
          channel: "instagram",
          status: "approved",
          error_code: "instagram_publish_permission_missing",
        }),
      }),
    ]);

    expect(screen.getByText(/no longer lets Gumroad post for you/u)).toBeDefined();
    expect(screen.getByRole("link", { name: "Reconnect Instagram" })).toBeDefined();
    expect(screen.getByRole("button", { name: "Post on Instagram" })).toHaveProperty("disabled", true);
  });

  it("offers a status check instead of the composer while a post is in flight", async () => {
    await renderCard([instagramChannel({ action: action({ channel: "instagram", status: "queued" }) })]);

    expect(screen.getByText(/on its way to Instagram/u)).toBeDefined();
    expect(screen.queryByRole("button", { name: "Post on Instagram" })).toBeNull();

    fetchMarketingRecommendations.mockResolvedValue([
      instagramChannel({ action: action({ channel: "instagram", status: "posted" }) }),
    ]);
    fireEvent.click(screen.getByRole("button", { name: "Check again" }));
    expect(await screen.findByText("Your launch post is live.")).toBeDefined();
    expect(fetchMarketingRecommendations).toHaveBeenLastCalledWith("abc", "instagram");
  });

  it.each([
    ["posted", null, "Post again"],
    ["failed", "instagram_post_result_unknown", "Post again"],
    ["failed", "instagram_unavailable", "Try again"],
    ["cancelled", null, "Write a new post"],
  ] as const)("starts another post only on request after %s %s", async (status, errorCode, label) => {
    await renderCard([instagramChannel({ action: action({ channel: "instagram", status, error_code: errorCode }) })]);
    expect(screen.queryByRole("button", { name: "Post on Instagram" })).toBeNull();
    startMarketingAction.mockResolvedValue(instagramChannel({ action: action({ id: "next", channel: "instagram" }) }));

    fireEvent.click(screen.getByRole("button", { name: label }));

    expect(await screen.findByRole("button", { name: "Post on Instagram" })).toBeDefined();
    expect(startMarketingAction).toHaveBeenCalledWith("abc", "instagram");
  });

  it("keeps one composer and restores each destination draft", async () => {
    const instagram = xChannel({
      channel: "instagram",
      label: "Instagram",
      handle: "fieldnotes",
      action: action({ id: "ig1", channel: "instagram", copy: "Instagram draft" }),
    });
    await renderCard([xChannel(), instagram, ...comingSoon.slice(1)]);
    fireEvent.change(screen.getByLabelText("Post text"), { target: { value: "Edited X draft" } });
    fireEvent.click(screen.getByRole("radio", { name: "Instagram" }));
    expect(screen.getAllByRole("textbox")).toHaveLength(1);
    expect(screen.getByLabelText("Post text")).toHaveProperty("value", "Instagram draft");
    fireEvent.change(screen.getByLabelText("Post text"), { target: { value: "Edited Instagram draft" } });
    fireEvent.click(screen.getByRole("radio", { name: "X" }));
    expect(screen.getByLabelText("Post text")).toHaveProperty("value", "Edited X draft");
    fireEvent.click(screen.getByRole("radio", { name: "Instagram" }));
    expect(screen.getByLabelText("Post text")).toHaveProperty("value", "Edited Instagram draft");
    expect(screen.getByText("Posting as @fieldnotes")).toBeDefined();
    expect(screen.queryByRole("radio", { name: "YouTube" })).toBeNull();
  });

  it("confirms and posts only the selected destination draft", async () => {
    const instagramAction = action({ id: "ig1", channel: "instagram", copy: "Instagram draft" });
    await renderCard([xChannel(), xChannel({ channel: "instagram", label: "Instagram", action: instagramAction })]);
    fireEvent.click(screen.getByRole("radio", { name: "Instagram" }));
    fireEvent.change(screen.getByLabelText("Post text"), { target: { value: "Edited Instagram draft" } });
    let finishPosting: ((value: Awaited<ReturnType<typeof executeMarketingAction>>) => void) | undefined;
    approveMarketingAction.mockResolvedValue({
      ...instagramAction,
      status: "approved",
      copy: "Edited Instagram draft",
    });
    executeMarketingAction.mockReturnValue(
      new Promise((resolve) => {
        finishPosting = resolve;
      }),
    );
    fireEvent.click(screen.getByRole("button", { name: "Post on Instagram" }));
    expect(screen.getByRole("dialog").textContent).toContain("Post on Instagram?");
    expect(executeMarketingAction).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Post now" }));
    await waitFor(() => expect(executeMarketingAction).toHaveBeenCalledWith("abc", "ig1", "reviewed"));
    expect(approveMarketingAction).toHaveBeenCalledWith("abc", "ig1", "reviewed", "Edited Instagram draft");
    expect(screen.getByRole("radio", { name: "X", hidden: true })).toHaveProperty("disabled", true);
    act(() =>
      finishPosting?.({
        action: { ...instagramAction, status: "posted", external_url: "https://instagram.com/p/example" },
        intent_url: "",
        connect_path: "",
      }),
    );
    expect(await screen.findByRole("link", { name: "View post on Instagram" })).toBeDefined();
    fireEvent.click(screen.getByRole("radio", { name: "X" }));
    expect(screen.getByRole("button", { name: "Post on X" })).toBeDefined();
  });

  it("does not restore another product's channels or drafts after a late response", async () => {
    let finishFirst: ((channels: MarketingChannel[]) => void) | undefined;
    fetchMarketingRecommendations.mockReturnValueOnce(
      new Promise((resolve) => {
        finishFirst = resolve;
      }),
    );
    const { rerender } = render(<ShareYourLaunchCard productPermalink="first" />);
    fetchMarketingRecommendations.mockResolvedValueOnce([xChannel({ action: action({ copy: "Second product" }) })]);
    rerender(<ShareYourLaunchCard productPermalink="second" />);
    await screen.findByDisplayValue("Second product");
    await act(() => Promise.resolve(finishFirst?.([xChannel()])));
    expect(screen.getByLabelText("Post text")).toHaveProperty("value", "Second product");
    expect(screen.queryByRole("radio")).toBeNull();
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
    expect(screen.getByText("Draft")).toBeDefined();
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

    expect(screen.getByText("Scheduled")).toBeDefined();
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

    expect(screen.getByText("Send complete")).toBeDefined();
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
    ["published", "Published", "Your launch post about Gumstein Letters is published."],
    ["sending", "Sending", "Your launch email about Gumstein Letters is being processed."],
    ["waiting", "Waiting", "Your launch email about Gumstein Letters is waiting to be processed."],
    ["incomplete", "Incomplete", "Your launch email about Gumstein Letters has not finished processing."],
    [
      "expired",
      "Not sent",
      "Your launch email about Gumstein Letters never got a turn under your daily limit for large emails.",
    ],
    [
      "abandoned",
      "Not sent",
      "A problem on our side stopped your launch email about Gumstein Letters before it reached anyone.",
    ],
    ["stopped", "Stopped", "Your launch email about Gumstein Letters was stopped because this newsletter was retired."],
    [
      "too_few_recipients",
      "Not sent",
      "Your launch email about Gumstein Letters wasn't sent because fewer than 5 customers matched its filters.",
    ],
  ] as const)("shows truthful %s email state", async (state, label, summary) => {
    await renderCard([
      emailChannel({ draft: { id: "draft1", subject: "Gumstein Letters", state, edit_url: "/emails/draft1/edit" } }),
    ]);
    expect(screen.getByText(label)).toBeDefined();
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
