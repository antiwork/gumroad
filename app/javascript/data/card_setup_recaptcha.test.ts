import { describe, expect, it, vi } from "vitest";

import { CardSetupRecaptcha } from "$app/data/card_setup_recaptcha";

const respond = (body: Record<string, unknown>, status = 200) => new Response(JSON.stringify(body), { status });

const setup = (...responses: Response[]) => {
  const run = vi.fn(({ challenge }: { challenge: boolean }) => Promise.resolve(challenge ? "challenge" : "token"));
  const send = vi.fn<(params: Record<string, unknown>) => Promise<Response>>();
  for (const response of responses) send.mockResolvedValueOnce(response);
  return { recaptcha: new CardSetupRecaptcha(run), run, send };
};

describe("CardSetupRecaptcha", () => {
  it("runs the CAPTCHA before the card setup and keeps the returned pass", async () => {
    const { recaptcha, run, send } = setup(respond({ checkout_recaptcha_pass: "pass", card_attempts_left: 2 }));

    await recaptcha.submit(send);

    expect(run).toHaveBeenCalledExactlyOnceWith({ challenge: false });
    expect(send).toHaveBeenCalledExactlyOnceWith({ "g-recaptcha-response": "token" });
    expect(recaptcha.pass).toEqual({ token: "pass", cardAttemptsLeft: 2 });
  });

  it("reuses the pass after a declined card instead of asking again", async () => {
    const { recaptcha, run, send } = setup(
      respond({ success: false, checkout_recaptcha_pass: "pass", card_attempts_left: 2 }, 422),
      respond({ success: true, checkout_recaptcha_pass: "pass", card_attempts_left: 1 }),
    );

    await recaptcha.submit(send);
    await recaptcha.submit(send);

    expect(run).toHaveBeenCalledOnce();
    expect(send).toHaveBeenLastCalledWith({ checkout_recaptcha_pass: "pass" });
  });

  it("keeps a live pass when the request does not reach the server", async () => {
    const { recaptcha, send, run } = setup();
    recaptcha.pass = { token: "live", cardAttemptsLeft: 2 };
    send.mockRejectedValueOnce(new Error("offline")).mockResolvedValueOnce(respond({ success: true }));

    await expect(recaptcha.submit(send)).rejects.toThrow("offline");
    await recaptcha.submit(send);

    expect(send).toHaveBeenLastCalledWith({ checkout_recaptcha_pass: "live" });
    expect(run).not.toHaveBeenCalled();
    expect(recaptcha.pass).toBeNull();
  });

  it("asks again once the pass has no card attempts left", async () => {
    const { recaptcha, run, send } = setup(
      respond({ success: false, checkout_recaptcha_pass: "pass", card_attempts_left: 0 }, 422),
      respond({ success: true }),
    );

    await recaptcha.submit(send);
    await recaptcha.submit(send);

    expect(run).toHaveBeenCalledTimes(2);
    expect(send).toHaveBeenLastCalledWith({ "g-recaptcha-response": "token" });
  });

  it("runs a new CAPTCHA when the server no longer accepts the pass", async () => {
    const { recaptcha, run, send } = setup(
      respond({ success: false, recaptcha_required: true }, 422),
      respond({ success: true, checkout_recaptcha_pass: "new", card_attempts_left: 2 }),
    );
    recaptcha.pass = { token: "expired", cardAttemptsLeft: 2 };

    const response = await recaptcha.submit(send);

    expect(response.ok).toBe(true);
    expect(run).toHaveBeenCalledOnce();
    expect(recaptcha.pass).toEqual({ token: "new", cardAttemptsLeft: 2 });
  });

  it("runs the image challenge once when the server offers it", async () => {
    const refused = { success: false, recaptcha_required: true, recaptcha_challenge_offer: "an-offer" };
    const { recaptcha, run, send } = setup(respond(refused, 422), respond(refused, 422));

    const response = await recaptcha.submit(send);

    expect(response.ok).toBe(false);
    expect(run.mock.calls).toEqual([[{ challenge: false }], [{ challenge: true }]]);
    expect(send).toHaveBeenLastCalledWith({
      "g-recaptcha-response": "challenge",
      recaptcha_challenge_offer: "an-offer",
    });
  });
});
