// @vitest-environment happy-dom
import { act, cleanup, render, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, expect, it, vi } from "vitest";

import { trackMediaLocationChanged } from "$app/data/media_location";
import Stream from "$app/pages/UrlRedirects/Stream";
import { createPlayer } from "$app/utils/videoPlayer";

const { handlers, page, player, props } = vi.hoisted(() => {
  const handlers: Record<string, (event?: unknown) => void> = {};
  const player = {
    on: vi.fn(),
    getDuration: () => 3711,
    getPlaylistIndex: vi.fn(() => 0),
    seek: vi.fn(),
    remove: vi.fn(),
    playlistItem: vi.fn(),
  };
  player.on.mockImplementation((name: string, callback: (event?: unknown) => void) => {
    handlers[name] = callback;
    return player;
  });
  const props = {
    playlist: [
      {
        sources: [],
        guid: "file-guid",
        title: "Session",
        tracks: [],
        external_id: "file-1",
        latest_media_location: { location: 3690 },
        content_length: null,
      },
      {
        // A null guid never arrives with the placeholder in practice; the guard is what keeps
        // String.replace from being handed null, so the placeholder has to come back untouched.
        sources: ["https://example.com/attachments/ef64f2fef0d6c776a337050020423fc0/original/session.mp4"],
        guid: null,
        title: "Outside the attachments layout",
        tracks: [],
        external_id: "file-2",
        latest_media_location: null,
        content_length: null,
      },
    ],
    index_to_play: 0,
    url_redirect_id: "redirect-1",
    purchase_id: "purchase-1",
    should_show_transcoding_notice: false,
    transcode_on_first_sale: false,
  };
  // Typed loosely so a test can hand the page a changed playlist; Stream reads it through cast.
  const page: { props: unknown } = { props };
  return { handlers, page, player, props };
});
vi.mock("@inertiajs/react", () => ({ usePage: () => page }));
vi.mock("$app/utils/videoPlayer", () => ({ createPlayer: vi.fn().mockResolvedValue(player) }));
vi.mock("$app/data/media_location", () => ({ trackMediaLocationChanged: vi.fn() }));
vi.mock("$app/data/consumption_analytics", () => ({ createConsumptionEvent: vi.fn() }));
vi.mock("$app/components/Download/TranscodingNoticeModal", () => ({ TranscodingNoticeModal: () => null }));
afterEach(() => {
  cleanup();
  vi.clearAllMocks();
  player.getPlaylistIndex.mockReset();
  page.props = props;
});

it("uses player duration for a nullable-length initial seek and progress write", async () => {
  render(<Stream />);
  await waitFor(() => expect(handlers.mediaReady).toBeDefined());
  act(() => {
    handlers.play?.();
    handlers.mediaReady?.();
  });
  expect(player.seek).not.toHaveBeenCalled();
  act(() => handlers.time?.({ position: 3690, duration: 3711 }));
  expect(trackMediaLocationChanged).toHaveBeenLastCalledWith(expect.objectContaining({ location: 3711 }));
});

it("skips the placeholder replacement when the file has no guid", async () => {
  render(<Stream />);
  await waitFor(() => expect(createPlayer).toHaveBeenCalled());
  const options = vi.mocked(createPlayer).mock.calls[0]?.[1];
  const playlist = options?.playlist ?? [];
  expect(playlist.map((video) => video.sources.map((source) => source.file))).toContainEqual([
    "https://example.com/attachments/ef64f2fef0d6c776a337050020423fc0/original/session.mp4",
  ]);
});

// The player can report play, and time from the start, before the item can be resumed. That time is
// not where the buyer was, so it must not replace the saved position the resume reads.
it("keeps the saved position until the item is resumed", async () => {
  const [first, second] = props.playlist;
  if (!first || !second) throw new Error("The playlist needs two items");
  page.props = { ...props, playlist: [{ ...first, latest_media_location: { location: 100 } }, { ...second }] };
  render(<Stream />);
  await waitFor(() => expect(handlers.mediaReady).toBeDefined());

  act(() => {
    handlers.play?.();
    handlers.time?.({ position: 1, duration: 3711 });
    handlers.mediaReady?.();
  });

  expect(player.seek).toHaveBeenLastCalledWith(100);
});

// The browser's own player knows an item's length, and so resumes it, before the item plays. JW
// Player only did once it played, and the position the buyer reached was then dropped, so coming
// back to the item started it where it was first resumed.
it("resumes an item where the buyer left it after being ready before it played", async () => {
  const [first, second] = props.playlist;
  if (!first || !second) throw new Error("The playlist needs two items");
  page.props = { ...props, playlist: [{ ...first, latest_media_location: { location: 100 } }, { ...second }] };
  render(<Stream />);
  await waitFor(() => expect(handlers.mediaReady).toBeDefined());

  act(() => {
    handlers.mediaReady?.();
    handlers.play?.();
    handlers.time?.({ position: 500, duration: 3711 });
  });
  expect(player.seek).toHaveBeenLastCalledWith(100);

  player.getPlaylistIndex.mockReturnValue(1);
  act(() => {
    handlers.mediaReady?.();
    handlers.play?.();
  });
  player.getPlaylistIndex.mockReturnValue(0);
  act(() => {
    handlers.mediaReady?.();
    handlers.play?.();
  });

  expect(player.seek).toHaveBeenLastCalledWith(500);
});
