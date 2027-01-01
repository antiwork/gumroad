import { beforeEach, describe, expect, it, vi } from "vitest";

import { updateSubscription, type UpdateSubscriptionPayload } from "$app/data/subscription";
import { request } from "$app/utils/request";

vi.mock("$app/utils/request", () => ({ request: vi.fn() }));
vi.stubGlobal("Routes", { subscription_path: (id: string) => `/subscriptions/${id}` });

const payload = (manage_session: string | null): UpdateSubscriptionPayload => ({
  cardParams: null,
  recaptchaResponse: null,
  subscription_id: "subscription",
  manage_session,
  variants: [],
  quantity: 2,
  contact_info: { email: "", full_name: "", street_address: "", state: "", zip_code: "", country: "", city: "" },
  declined: false,
  perceived_upgrade_price_cents: 0,
});

describe("updateSubscription", () => {
  beforeEach(() => vi.mocked(request).mockResolvedValue(new Response(null, { status: 404 })));

  it("sends the session and says that the page has expired once the server refuses it", async () => {
    await expect(updateSubscription(payload("signed"))).resolves.toEqual({
      type: "error",
      message: "This page has expired. Open it again to make changes.",
      expired: true,
    });
    expect(request).toHaveBeenCalledWith(
      expect.objectContaining({
        url: "/subscriptions/subscription",
        data: expect.objectContaining({ manage_session: "signed", quantity: 2 }),
      }),
    );
  });

  it("distinguishes a CAPTCHA retry from a request for the member's confirmation", async () => {
    vi.mocked(request)
      .mockResolvedValueOnce(Response.json({ success: false, recaptcha_required: true, error_message: "Try again." }))
      .mockResolvedValueOnce(
        Response.json({ success: false, requires_member_confirmation: true, error_message: "Check your email." }),
      );

    await expect(updateSubscription(payload("signed"))).resolves.toEqual({ type: "recaptcha-required" });
    await expect(updateSubscription(payload("signed"))).resolves.toEqual({
      type: "confirmation_sent",
      message: "Check your email.",
    });
  });

  it.each([
    [{ card_refused: true }, true],
    [{}, false],
  ])("tells a refused card from every other failure", async (answer, cardRefused) => {
    vi.mocked(request).mockResolvedValue(
      Response.json({ success: false, error_message: "Your card was declined.", ...answer }),
    );
    await expect(updateSubscription(payload("signed"))).resolves.toEqual({
      type: "error",
      message: "Your card was declined.",
      cardRefused,
    });
  });

  it("keeps the general error for a page that was opened without a session", async () => {
    await expect(updateSubscription(payload(null))).resolves.toEqual({
      type: "error",
      message: "Sorry, something went wrong.",
    });
  });
});
