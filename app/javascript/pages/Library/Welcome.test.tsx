// @vitest-environment happy-dom
import { act, cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { SCENE_DURATION_MS } from "$app/components/Library/WelcomeScene";
import { LoggedInUserProvider } from "$app/components/LoggedInUser";

import LibraryWelcomePage from "./Welcome";

const mocks = vi.hoisted(() => ({
  usePage: vi.fn(),
  usePoll: vi.fn(),
  stopPoll: vi.fn(),
  prefetch: vi.fn(),
  visit: vi.fn(),
}));

vi.mock("@inertiajs/react", () => ({
  usePage: mocks.usePage,
  usePoll: mocks.usePoll,
  router: { prefetch: mocks.prefetch, visit: mocks.visit },
  Link: ({ href, children }: { href: string; children: React.ReactNode }) => <a href={href}>{children}</a>,
}));

beforeAll(() => {
  Object.assign(globalThis, { Routes: { library_path: () => "/library" } });
});

beforeEach(() => {
  vi.useFakeTimers();
  mocks.usePoll.mockReturnValue({ start: vi.fn(), stop: mocks.stopPoll });
});

afterEach(() => {
  cleanup();
  vi.useRealTimers();
  vi.unstubAllGlobals();
  vi.clearAllMocks();
});

const products = [
  { id: "a", thumbnail_url: "https://files.test/a.png", native_type: "ebook" },
  { id: "b", thumbnail_url: null, native_type: "course" },
];

const setProps = (ready: boolean) => mocks.usePage.mockReturnValue({ props: { products, ready } });
const wait = (milliseconds: number) => {
  act(() => {
    vi.advanceTimersByTime(milliseconds);
  });
};
const page = () => (
  <LoggedInUserProvider value={null}>
    <LibraryWelcomePage />
  </LoggedInUserProvider>
);

describe("LibraryWelcomePage", () => {
  it("plays the whole scene, then opens the library that it loaded in the meantime", () => {
    setProps(true);
    render(page());

    expect(screen.getByRole("heading", { level: 1 })).toBeTruthy();
    expect(screen.getByRole("link", { name: "Go to library" }).getAttribute("href")).toBe("/library");
    expect(mocks.usePoll).toHaveBeenLastCalledWith(1_000, { only: ["ready"] }, { autoStart: false });
    expect(mocks.prefetch).toHaveBeenCalledExactlyOnceWith("/library");

    wait(SCENE_DURATION_MS - 1);
    expect(mocks.visit).not.toHaveBeenCalled();

    wait(1);
    expect(mocks.visit).toHaveBeenCalledExactlyOnceWith("/library", expect.objectContaining({ replace: true }));

    wait(60_000);
    expect(mocks.visit).toHaveBeenCalledOnce();
  });

  it("waits for the purchases that still have to join the library", () => {
    setProps(false);
    const { rerender } = render(page());
    expect(mocks.usePoll).toHaveBeenLastCalledWith(1_000, { only: ["ready"] }, { autoStart: true });

    wait(SCENE_DURATION_MS + 1_000);
    expect(mocks.stopPoll).not.toHaveBeenCalled();
    expect(mocks.visit).not.toHaveBeenCalled();

    setProps(true);
    rerender(page());
    expect(mocks.stopPoll).toHaveBeenCalled();
    expect(mocks.prefetch).not.toHaveBeenCalled();
    expect(mocks.visit).toHaveBeenCalledExactlyOnceWith("/library", expect.objectContaining({ replace: true }));
  });

  it("opens the library after ten seconds at the latest", () => {
    setProps(false);
    render(page());

    wait(9_999);
    expect(mocks.visit).not.toHaveBeenCalled();

    wait(1);
    expect(mocks.visit).toHaveBeenCalledExactlyOnceWith("/library", expect.objectContaining({ replace: true }));
  });

  it("opens the library sooner for people who prefer less motion", () => {
    vi.stubGlobal("matchMedia", (query: string) => ({ matches: query === "(prefers-reduced-motion: reduce)" }));
    setProps(true);
    render(page());

    wait(1_500);
    expect(mocks.visit).toHaveBeenCalledExactlyOnceWith("/library", expect.objectContaining({ replace: true }));
  });
});
