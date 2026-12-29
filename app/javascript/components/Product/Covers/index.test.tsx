// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { AssetPreview } from "$app/parsers/product";

import { Covers } from "$app/components/Product/Covers";
import { Image as ImageCover } from "$app/components/Product/Covers/Image";

// The video cover sets up a player on mount. Stub it so the component renders without
// loading one, and so the setup options can be asserted.
const createPlayer = vi.hoisted(() =>
  vi.fn((_containerId: string, _options: Record<string, unknown>) => Promise.resolve({ remove: vi.fn() })),
);
vi.mock("$app/utils/videoPlayer", () => ({ createPlayer }));

// happy-dom reports every element as 0x0 and has no ResizeObserver, but a cover item
// only renders its child once it has measured a non-zero width. Give it both.
class ResizeObserverStub {
  callback: () => void;
  constructor(callback: () => void) {
    this.callback = callback;
  }
  observe() {
    this.callback();
  }
  disconnect() {}
}
vi.stubGlobal("ResizeObserver", ResizeObserverStub);
Object.defineProperty(HTMLElement.prototype, "clientWidth", { configurable: true, value: 670 });
Object.defineProperty(HTMLElement.prototype, "clientHeight", { configurable: true, value: 376 });

afterEach(() => {
  cleanup();
  createPlayer.mockReset();
});

const cover = (overrides: Partial<AssetPreview> = {}): AssetPreview => ({
  type: "video",
  filetype: "mp4",
  id: "cover-1",
  url: "https://example.test/cover.mp4",
  original_url: "https://example.test/cover-original.mp4",
  thumbnail: null,
  width: 670,
  height: 376,
  native_width: 1920,
  native_height: 1080,
  ...overrides,
});

const portrait = (overrides: Partial<AssetPreview> = {}) =>
  cover({ width: 670, height: 1191, native_width: 1080, native_height: 1920, ...overrides });

const renderCovers = (covers: AssetPreview[], activeCoverId = covers[0]?.id ?? null) =>
  render(<Covers covers={covers} activeCoverId={activeCoverId} setActiveCoverId={() => {}} />);

const frame = (container: HTMLElement) => container.querySelector<HTMLElement>("figure > div");

describe("Covers", () => {
  it("makes cover tabs keyboard reachable and supports arrow navigation with wrapping", () => {
    const covers = [cover({ type: "image" }), cover({ id: "cover-2", type: "image" })];
    const Harness = () => {
      const [activeCoverId, setActiveCoverId] = React.useState<string | null>("cover-1");
      return <Covers covers={covers} activeCoverId={activeCoverId} setActiveCoverId={setActiveCoverId} />;
    };
    render(<Harness />);
    const first = screen.getByRole<HTMLButtonElement>("tab", { name: "Show cover 1" });
    const second = screen.getByRole<HTMLButtonElement>("tab", { name: "Show cover 2" });
    expect(first.tagName).toBe("BUTTON");
    expect(first.tabIndex).toBe(0);
    expect(second.tabIndex).toBe(-1);
    fireEvent.keyDown(first, { key: "ArrowRight" });
    expect(second.getAttribute("aria-selected")).toBe("true");
    expect(document.activeElement).toBe(second);
    fireEvent.keyDown(second, { key: "ArrowRight" });
    expect(first.getAttribute("aria-selected")).toBe("true");
    expect(document.activeElement).toBe(first);
    fireEvent.keyDown(first, { key: "End" });
    expect(document.activeElement).toBe(second);
    fireEvent.keyDown(second, { key: "Home" });
    expect(document.activeElement).toBe(first);
  });

  // The indicator row is hidden over a video or embed cover. Unmounting it there removed the tab
  // the keyboard user had just focused, so focus fell to the body and the arrow keys went dead.
  it("keeps keyboard navigation working once a video cover hides the indicators", () => {
    const covers = [cover({ type: "image", filetype: "png" }), cover({ id: "cover-2", type: "video" })];
    const Harness = () => {
      const [activeCoverId, setActiveCoverId] = React.useState<string | null>("cover-1");
      return <Covers covers={covers} activeCoverId={activeCoverId} setActiveCoverId={setActiveCoverId} />;
    };
    render(<Harness />);
    const first = screen.getByRole<HTMLButtonElement>("tab", { name: "Show cover 1" });
    first.focus();

    fireEvent.keyDown(first, { key: "ArrowRight" });
    const second = screen.getByRole<HTMLButtonElement>("tab", { name: "Show cover 2" });
    expect(second.getAttribute("aria-selected")).toBe("true");
    expect(document.activeElement).toBe(second);
    // Hidden from the player it covers, but still mounted and still receiving pointer-free clicks.
    const tablist = screen.getByRole("tablist");
    expect(tablist.className).toContain("opacity-0");
    expect(tablist.className).toContain("pointer-events-none");

    fireEvent.keyDown(second, { key: "ArrowLeft" });
    expect(first.getAttribute("aria-selected")).toBe("true");
    expect(document.activeElement).toBe(first);
  });

  it("shapes the frame to a landscape cover's own ratio", () => {
    const { container } = renderCovers([cover()]);

    expect(frame(container)?.style.aspectRatio).toBe("1920 / 1080");
  });

  // Capping a landscape frame is what shrank every cover on the storefront in #1570: the
  // cap cannot narrow the frame, so once it is shorter than the ratio `object-contain`
  // shrinks the cover in both axes and leaves side bars. Landscape needs no cap.
  it("does not cap the height of a landscape frame, which would pillarbox the cover", () => {
    const { container } = renderCovers([cover({ native_width: 1280, native_height: 720 })]);

    expect(frame(container)?.style.aspectRatio).toBe("1280 / 720");
    expect(frame(container)?.style.maxHeight).toBe("");
  });

  // Square is the boundary the `height > width` test turns on, and it belongs on the
  // uncapped side: its derived height is the column width, not a runaway.
  it("does not cap the height of a square frame", () => {
    const { container } = renderCovers([cover({ native_width: 1000, native_height: 1000 })]);

    expect(frame(container)?.style.aspectRatio).toBe("1000 / 1000");
    expect(frame(container)?.style.maxHeight).toBe("");
  });

  it("shapes the frame to a portrait cover and caps its height so the buy box stays in view", () => {
    const { container } = renderCovers([portrait()]);

    expect(frame(container)?.style.aspectRatio).toBe("1080 / 1920");
    expect(frame(container)?.style.maxHeight).toBe("80svh");
  });

  // Previously the ratio came from covers[0] no matter which cover was on screen, so a
  // portrait cover behind a landscape one was fit into a 16:9 frame and cropped.
  it("follows the active cover rather than the first one", () => {
    const { container } = renderCovers([cover(), portrait({ id: "cover-2" })], "cover-2");

    expect(frame(container)?.style.aspectRatio).toBe("1080 / 1920");
  });

  // The frame must keep the column's full width whatever the ratio: the carousel picks
  // the active cover by comparing scroll offsets against panel widths, so a frame that
  // narrowed for portrait covers would bounce a two-cover carousel back to the first.
  it("keeps the frame full-width so the carousel's scroll maths still holds", () => {
    const { container } = renderCovers([portrait()]);

    expect(frame(container)?.style.width).toBe("100%");
  });

  it("leaves the frame unshaped when the active cover has no recorded dimensions", () => {
    const { container } = renderCovers([cover({ native_width: null, native_height: null })]);

    expect(frame(container)?.style.aspectRatio).toBe("");
    expect(frame(container)?.style.maxHeight).toBe("");
    expect(frame(container)?.style.width).toBe("");
  });

  // Zero is a real legacy value -- an old oEmbed row storing "auto" parses to 0 -- so the
  // guards check falsiness rather than `!== null`. Every other dimension-less example here
  // uses null, which would still pass if a guard were tightened to a null check.
  it("leaves the frame unshaped when the active cover reports zero dimensions", () => {
    const { container } = renderCovers([cover({ native_width: 0, native_height: 0 })]);

    expect(frame(container)?.style.aspectRatio).toBe("");
    expect(frame(container)?.style.maxHeight).toBe("");
  });

  it("keeps the thumbnail variant unshaped", () => {
    const { container } = render(
      <Covers covers={[portrait()]} activeCoverId="cover-1" setActiveCoverId={() => {}} isThumbnail />,
    );

    expect(frame(container)?.style.aspectRatio).toBe("");
  });

  // A cover video the buyer had started kept playing, and kept downloading its stream, after
  // the product page that showed it was gone.
  it("removes the player when the cover goes away", async () => {
    const player = { remove: vi.fn() };
    createPlayer.mockResolvedValueOnce(player);
    const { unmount } = renderCovers([portrait()]);
    await waitFor(() => expect(createPlayer).toHaveBeenCalled());
    await createPlayer.mock.results[0]?.value;

    unmount();

    expect(player.remove).toHaveBeenCalledOnce();
  });

  it("removes a player that finishes setting up after the cover is gone", async () => {
    const player = { remove: vi.fn() };
    let finishSetup = (_player: typeof player) => {};
    createPlayer.mockImplementationOnce(() => new Promise((resolve) => (finishSetup = resolve)));
    const { unmount } = renderCovers([portrait()]);
    await waitFor(() => expect(createPlayer).toHaveBeenCalled());

    unmount();
    finishSetup(player);

    await waitFor(() => expect(player.remove).toHaveBeenCalledOnce());
  });

  it("lets a click on the video reach its native controls", () => {
    const { container } = renderCovers([portrait()]);
    const box = container.querySelector<HTMLElement>("[role=tabpanel] > div");
    const video = document.createElement("video");
    box?.querySelector("div")?.append(video);

    // fireEvent returns false when a handler called preventDefault.
    expect(fireEvent.click(video)).toBe(true);
    expect(box && fireEvent.click(box)).toBe(false);
  });

  it("sizes the video box by ratio so it shrinks to fit the capped frame", () => {
    const { container } = renderCovers([portrait()]);
    const box = container.querySelector<HTMLElement>("[role=tabpanel] > div");

    expect(box?.style.aspectRatio).toBe("1080 / 1920");
    expect(box?.style.height).toBe("100%");
    // The old percentage padding derives height from width alone, so a portrait video
    // ignored the frame's height cap and spilled out of the figure.
    expect(box?.style.paddingBottom).toBe("");
  });

  it("keeps the old percentage-padding box for a video with no recorded dimensions", () => {
    // CoverItem needs both dimension pairs before it renders a player at all, so this
    // also pins that an old dimension-less upload reaches neither the ratio nor the cap.
    renderCovers([cover({ native_width: null, native_height: null })]);

    expect(createPlayer).not.toHaveBeenCalled();
  });

  it("still renders the carousel arrows for a multi-cover product", () => {
    renderCovers([cover(), portrait({ id: "cover-2" })]);

    expect(screen.getByRole("button", { name: "Show next cover" })).toBeTruthy();
  });

  // The panel has to fill the frame's capped height, or the cover overflows past the
  // bottom of the figure — but only when the frame HAS a definite height to fill. A
  // percentage height is not enough: Safari resolves it against the height before the cap.
  it("gives the cover panel the frame's height only when the frame is shaped", () => {
    const { container: shaped } = renderCovers([portrait()]);
    expect(shaped.querySelector("[role=tabpanel]")?.className).toContain("self-stretch");
    expect(shaped.querySelector("[role=tabpanel]")?.className).not.toContain("h-full");

    cleanup();
    const { container: unshaped } = renderCovers([cover({ native_width: null, native_height: null })]);
    expect(unshaped.querySelector("[role=tabpanel]")?.className).not.toContain("self-stretch");
  });

  // Once the frame is shaped, the cover can be narrower than it (the height cap), so
  // the decorative tiled artwork behind it becomes visible and reads as a glitch.
  it("drops the tiled placeholder artwork behind a shaped frame and keeps it otherwise", () => {
    renderCovers([portrait()]);
    expect(screen.getByLabelText("Product preview").className).toContain("bg-background");
    expect(screen.getByLabelText("Product preview").className).not.toContain("product-cover-placeholder");

    cleanup();
    renderCovers([cover({ native_width: null, native_height: null })]);
    expect(screen.getByLabelText("Product preview").className).toContain("product-cover-placeholder");
  });

  // A `height: 100%` box inside a frame with no definite height resolves to auto and,
  // with only an aspect ratio to go on, collapses to nothing. That happens to a sibling
  // cover whenever the ACTIVE cover has no recorded dimensions.
  it("keeps the width-derived box for a sibling cover while the frame is unshaped", () => {
    const { container } = renderCovers(
      [cover({ id: "no-dimensions", native_width: null, native_height: null }), cover({ id: "sibling" })],
      "no-dimensions",
    );
    const siblingBox = container.querySelector<HTMLElement>("#sibling > div");

    expect(siblingBox?.style.paddingBottom).not.toBe("");
    expect(siblingBox?.style.height).toBe("");
  });

  // Capping the frame's height affects every cover TYPE, not just video. An image or
  // embed sized from its width alone overflows a capped frame and gets cropped top and
  // bottom — which is the bug this PR fixes, reintroduced on a different cover type.
  it("keeps a portrait image cover inside the capped frame instead of cropping it", () => {
    const { container } = renderCovers([portrait({ type: "image", filetype: "png" })]);
    const image = container.querySelector<HTMLImageElement>("img");

    expect(image?.className).toContain("max-h-full");
    expect(image?.className).toContain("object-contain");
  });

  it("sizes a portrait embed cover by ratio so it shrinks to fit the capped frame", () => {
    const { container } = renderCovers([portrait({ type: "oembed", filetype: null })]);
    const box = container.querySelector<HTMLElement>("[role=tabpanel] > div");

    expect(box?.style.aspectRatio).toBe("1080 / 1920");
    expect(box?.style.height).toBe("100%");
    expect(box?.style.paddingBottom).toBe("");
  });

  // A gallery can hold up to 15 covers, so eager-loading every one of them downloaded the
  // whole gallery on page load. Only the first cover is what the buyer lands on.
  it("fetches the first cover eagerly and defers the rest", () => {
    const covers = [
      cover({ id: "first", type: "image", filetype: "png" }),
      cover({ id: "second", type: "image", filetype: "png" }),
      cover({ id: "third", type: "image", filetype: "png" }),
    ];
    const { container } = renderCovers(covers);
    const images = Array.from(container.querySelectorAll<HTMLImageElement>("img"));

    expect(images).toHaveLength(3);
    expect(images[0]?.getAttribute("loading")).toBe("eager");
    expect(images[1]?.getAttribute("loading")).toBe("lazy");
    expect(images[2]?.getAttribute("loading")).toBe("lazy");
  });

  it("keeps the old percentage-padding box for an embed with no recorded dimensions", () => {
    const { container } = renderCovers([
      cover({ type: "oembed", filetype: null, native_width: null, native_height: null }),
    ]);

    // No native dimensions means CoverItem renders nothing at all, so there is no box to
    // reshape — the same fallback the video path takes.
    expect(container.querySelector("[role=tabpanel] > div")).toBeNull();
  });

  // The frame keeps the full width of the column and the shape of the active cover, so a cover
  // with another shape leaves empty space on two sides.
  describe("the space around an image cover", () => {
    const drawImage = vi.fn((_source: unknown, _x: number, _y: number, _width: number, _height: number) => {});

    beforeEach(() => {
      // happy-dom has no canvas and loads no pictures.
      vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockReturnValue(
        // eslint-disable-next-line @typescript-eslint/consistent-type-assertions
        { drawImage } as unknown as CanvasRenderingContext2D,
      );
      vi.spyOn(HTMLImageElement.prototype, "naturalWidth", "get").mockReturnValue(1000);
      vi.spyOn(HTMLImageElement.prototype, "naturalHeight", "get").mockReturnValue(2000);
    });

    afterEach(() => {
      vi.restoreAllMocks();
      drawImage.mockReset();
    });

    const image = (native_width: number, native_height: number, id = "cover-1") =>
      cover({ id, type: "image", filetype: "png", native_width, native_height });
    const getBars = (container: HTMLElement) => Array.from(container.querySelectorAll("canvas"));
    const getBarStyles = (container: HTMLElement) => getBars(container).map((bar) => bar.getAttribute("style"));
    // The bars come after the picture is decoded, which happy-dom answers with a resolved promise.
    const loadPictures = (container: HTMLElement) =>
      act(async () => {
        container.querySelectorAll("img").forEach((picture) => fireEvent.load(picture));
        await Promise.resolve();
      });
    // The parts of the cover that the bars take their colors from.
    const getPartsRead = () =>
      drawImage.mock.calls
        .filter(([source]) => source instanceof HTMLImageElement)
        .map(([, x, y, width, height]) => ({ left: x, right: x + width, top: y, bottom: y + height }));

    it("fills both sides of a narrow cover from the cover's own edges once it has loaded", async () => {
      const { container } = renderCovers([image(1000, 2000)]);
      expect(getBars(container)).toHaveLength(0);

      await loadPictures(container);

      // The panel is 670x376, so the cover is 188px wide in it. Each bar reaches 2px under the cover.
      expect(getBarStyles(container)).toEqual([
        "left: 0px; top: 0px; width: 243px; height: 100%;",
        "right: 0px; top: 0px; width: 243px; height: 100%;",
      ]);
      expect(getBars(container).every((bar) => bar.getAttribute("aria-hidden") === "true")).toBe(true);
      expect(getPartsRead()).toHaveLength(8);
      const [leftBar, rightBar] = [getPartsRead().slice(0, 4), getPartsRead().slice(4)];
      expect(leftBar.every((part) => part.left === 0 && part.right <= 8)).toBe(true);
      expect(rightBar.every((part) => part.left >= 992 && part.right === 1000)).toBe(true);
    });

    it("fills the space above and below a cover that is wider than the frame", async () => {
      const { container } = renderCovers([image(3350, 1000)]);

      await loadPictures(container);

      expect(getBarStyles(container)).toEqual([
        "top: 0px; left: 0px; width: 100%; height: 90px;",
        "bottom: 0px; left: 0px; width: 100%; height: 90px;",
      ]);
    });

    it.each([
      { coverWidth: 188, barWidth: 241 },
      { coverWidth: 520, barWidth: 75 },
    ])("keeps text at the middle of an edge out of a $barWidth px wide bar", async ({ coverWidth }) => {
      const { container } = renderCovers([image(coverWidth, 376)]);

      await loadPictures(container);

      expect(getPartsRead()).toHaveLength(8);
      expect(getPartsRead().every((part) => part.bottom <= 500 || part.top >= 1500)).toBe(true);
    });

    it("reads the whole edge for a narrow bar, which has to match the cover beside it", async () => {
      const { container } = renderCovers([image(640, 376)]);

      await loadPictures(container);

      expect(getPartsRead().slice(0, 2)).toMatchObject([
        { top: 0, bottom: 1000 },
        { top: 1000, bottom: 2000 },
      ]);
    });

    it("paints the bars again when a larger file of the cover loads", async () => {
      const { container } = renderCovers([image(1000, 2000)]);
      await loadPictures(container);
      expect(getPartsRead()).toHaveLength(8);

      await loadPictures(container);

      expect(getPartsRead()).toHaveLength(16);
    });

    describe("when a swipe reaches a cover of another shape", () => {
      const covers = [image(1340, 752, "landscape"), image(1000, 2000, "portrait")];
      // The frame takes the shape of the active cover. The test's ResizeObserver never reports it, and the
      // browser's own reports it only after it has painted the frame once.
      const swipeToPortrait = (rerender: (ui: React.ReactElement) => void) => {
        vi.spyOn(HTMLElement.prototype, "clientHeight", "get").mockReturnValue(700);
        rerender(<Covers covers={covers} activeCoverId="portrait" setActiveCoverId={() => {}} />);
      };

      it("fits the bars of both covers to the new frame at once", async () => {
        const { container, rerender } = renderCovers(covers);
        await loadPictures(container);
        expect(getBarStyles(container)).toEqual([
          "left: 0px; top: 0px; width: 243px; height: 100%;",
          "right: 0px; top: 0px; width: 243px; height: 100%;",
        ]);
        drawImage.mockClear();

        swipeToPortrait(rerender);

        expect(getBarStyles(container)).toEqual([
          "top: 0px; left: 0px; width: 100%; height: 164px;",
          "bottom: 0px; left: 0px; width: 100%; height: 164px;",
          "left: 0px; top: 0px; width: 162px; height: 100%;",
          "right: 0px; top: 0px; width: 162px; height: 100%;",
        ]);
        expect(getPartsRead().length).toBeGreaterThanOrEqual(8);
      });

      it("does not draw a cover whose larger file failed to load, which would throw", async () => {
        const { container, rerender } = renderCovers(covers);
        await loadPictures(container);
        drawImage.mockClear();
        vi.spyOn(HTMLImageElement.prototype, "naturalWidth", "get").mockReturnValue(0);

        swipeToPortrait(rerender);

        expect(getBars(container)).toHaveLength(4);
        expect(drawImage).not.toHaveBeenCalled();
      });
    });

    it("adds no bars when the cover cannot be decoded", async () => {
      const decode = vi.spyOn(HTMLImageElement.prototype, "decode").mockRejectedValue(new Error("Broken picture"));
      const { container } = renderCovers([image(1000, 2000)]);

      await loadPictures(container);

      expect(decode).toHaveBeenCalledTimes(1);
      expect(getBars(container)).toHaveLength(0);
    });

    // Chrome softens a picture that is alone in its layer, and a picture on top of a canvas gets a layer of its own.
    it("gives a cover with bars a background, so that it is not alone in its layer", () => {
      // Read from the markup, because happy-dom drops a color it does not know.
      const getMarkup = (bars: React.ComponentProps<typeof ImageCover>["bars"]) =>
        renderToStaticMarkup(
          <ImageCover
            cover={image(1000, 2000)}
            dimensions={{ width: 670, height: 376 }}
            frameIsShaped
            loading="eager"
            bars={bars}
          />,
        );

      // Not `rgb()`: Chrome rounds one this faint to fully transparent.
      expect(getMarkup({ sides: ["left", "right"], size: 241, length: 376 })).toContain(
        "background-color:color(srgb 0 0 0 / 0.001)",
      );
      expect(getMarkup(null)).not.toContain("background-color");
    });

    it("adds nothing around a cover that fills the frame, and does no work for it", async () => {
      const decode = vi.spyOn(HTMLImageElement.prototype, "decode");
      const { container } = renderCovers([image(1340, 752)]);

      await loadPictures(container);

      expect(getBars(container)).toHaveLength(0);
      expect(decode).not.toHaveBeenCalled();
      expect(drawImage).not.toHaveBeenCalled();
    });
  });
});
