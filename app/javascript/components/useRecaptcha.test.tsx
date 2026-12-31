// @vitest-environment happy-dom
import { act, cleanup, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { useIsRecaptchaChallengeOpen } from "$app/components/recaptchaChallenge";
import { useRecaptcha } from "$app/components/useRecaptcha";

describe("whether Google's picture test is open", () => {
  const execute = vi.fn();
  const Form = () => {
    const recaptcha = useRecaptcha({ siteKey: "key" });
    return (
      <>
        {recaptcha.container}
        <button onClick={() => void recaptcha.execute().catch(() => {})}>Pay</button>
        <output>{useIsRecaptchaChallengeOpen() ? "open" : "closed"}</output>
      </>
    );
  };
  const state = () => screen.getByRole("status").textContent;

  beforeEach(() => {
    vi.stubGlobal("grecaptcha", {
      enterprise: {
        ready: (done: () => void) => done(),
        render: () => 0,
        reset: vi.fn(),
        execute,
        getResponse: () => "",
      },
    });
    vi.spyOn(document.head, "appendChild").mockImplementation((script) => {
      if (script instanceof HTMLScriptElement) setTimeout(() => script.dispatchEvent(new Event("load")));
      return script;
    });
  });

  afterEach(() => {
    cleanup();
    document.body.replaceChildren();
    vi.restoreAllMocks();
    vi.unstubAllGlobals();
  });

  it("follows what Google shows, hides and takes away", async () => {
    render(<Form />);
    act(() => screen.getByRole("button").click());
    await waitFor(() => expect(execute).toHaveBeenCalled());

    // Google adds its frame inside a hidden box, and shows the box when it wants to ask.
    const box = document.createElement("div");
    box.style.visibility = "hidden";
    const inner = document.createElement("div");
    box.append(inner);
    document.body.append(box);
    const frame = document.createElement("iframe");
    frame.src = "about:blank#google.com/recaptcha";
    inner.append(frame);
    await new Promise((resolve) => setTimeout(resolve));
    expect(state()).toBe("closed");

    for (const [visibility, expected] of [
      ["visible", "open"],
      ["hidden", "closed"],
      ["visible", "open"],
    ] as const) {
      box.style.visibility = visibility;
      await waitFor(() => expect(state()).toBe(expected));
    }

    frame.remove();
    await waitFor(() => expect(state()).toBe("closed"));
  });
});
