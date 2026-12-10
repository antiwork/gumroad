// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { SetupGuide, type SetupGuideStep } from "$app/components/SetupGuide";

const step = (key: string, overrides: Partial<SetupGuideStep> = {}): SetupGuideStep => ({
  key,
  title: `Title of ${key}`,
  description: `Why ${key} matters.`,
  link: `/${key}`,
  cta: `Do ${key}`,
  done: false,
  locked: false,
  optional: false,
  ...overrides,
});

const steps = [
  step("product", { done: true }),
  step("payouts"),
  step("follow_form"),
  step("broadcast", { locked: true }),
  step("social", { optional: true }),
];

const rows = () => within(screen.getByRole("list")).getAllByRole("listitem");
const toggle = () => screen.getByRole("button", { name: /done/u });

afterEach(() => {
  cleanup();
  window.localStorage.clear();
});

describe("SetupGuide", () => {
  it("shows only the next step and its action", () => {
    render(<SetupGuide steps={steps} onDismiss={() => undefined} />);

    expect(rows()).toHaveLength(1);
    expect(rows()[0]?.textContent).toContain("Title of payouts");
    expect(rows()[0]?.textContent).toContain("Why payouts matters.");
    expect(screen.getByRole("link", { name: "Do payouts" }).getAttribute("href")).toBe("/payouts");
    expect(toggle().getAttribute("aria-expanded")).toBe("false");
  });

  it("counts the required steps and leaves optional ones out of the count", () => {
    render(<SetupGuide steps={steps} onDismiss={() => undefined} />);

    expect(toggle().textContent).toContain("1 of 4 done");
  });

  it("lists every step in order once opened, and gives only undone, unlocked steps a link", () => {
    render(<SetupGuide steps={steps} onDismiss={() => undefined} />);
    fireEvent.click(toggle());

    expect(toggle().getAttribute("aria-expanded")).toBe("true");
    // A finished step is one line, and a locked one gives its reason in place of an action.
    expect(rows().map((row) => row.textContent)).toEqual([
      "Title of product (done)",
      "Title of payoutsWhy payouts matters.Do payouts",
      "Title of follow_formWhy follow_form matters.Do follow_form",
      "Title of broadcast (locked)Why broadcast matters.",
      "Title of socialOptionalWhy social matters.Do social",
    ]);
    expect(screen.getAllByRole("link").map((link) => link.getAttribute("href"))).toEqual([
      "/payouts",
      "/follow_form",
      "/social",
    ]);
  });

  it("shows a locked step only when nothing else is left to do", () => {
    render(
      <SetupGuide
        steps={[
          step("product", { done: true }),
          step("broadcast", { locked: true }),
          step("social", { optional: true }),
        ]}
        onDismiss={() => undefined}
      />,
    );

    expect(rows()[0]?.textContent).toContain("Title of broadcast");
    expect(screen.queryByRole("link")).toBeNull();
  });

  it("renders nothing once every required step is done", () => {
    const { container } = render(
      <SetupGuide
        steps={[step("product", { done: true }), step("social", { optional: true })]}
        onDismiss={() => undefined}
      />,
    );

    expect(container.textContent).toBe("");
  });

  it("opens the full list again on the next visit", async () => {
    render(<SetupGuide steps={steps} onDismiss={() => undefined} />);
    fireEvent.click(toggle());
    cleanup();

    render(<SetupGuide steps={steps} onDismiss={() => undefined} />);

    expect(await screen.findByText("Title of social")).toBeTruthy();
  });

  it("still opens and closes when the browser blocks preference storage", () => {
    const storage = vi.spyOn(window, "localStorage", "get").mockImplementation(() => {
      throw new DOMException("Storage unavailable", "SecurityError");
    });
    try {
      render(<SetupGuide steps={steps} onDismiss={() => undefined} />);

      fireEvent.click(toggle());
      expect(rows()).toHaveLength(5);
      fireEvent.click(toggle());
      expect(rows()).toHaveLength(1);
    } finally {
      storage.mockRestore();
    }
  });

  it("asks before hiding the guide for good", () => {
    const onDismiss = vi.fn();
    render(<SetupGuide steps={steps} onDismiss={onDismiss} />);

    fireEvent.click(screen.getByRole("button", { name: "Dismiss getting started" }));
    fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
    expect(onDismiss).not.toHaveBeenCalled();

    fireEvent.click(screen.getByRole("button", { name: "Dismiss getting started" }));
    fireEvent.click(screen.getByRole("button", { name: "Yes, hide it" }));
    expect(onDismiss).toHaveBeenCalledTimes(1);
  });
});
