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

// Reads the colors of a cover, which the canvas in this file does not have. plainSides.test.tsx covers it.
vi.mock("$app/components/Product/Covers/plainSides", () => ({
  flattenPlainSides: (picture: HTMLCanvasElement) => picture,
}));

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
    type Size = { width: number; height: number };
    let draws: { source: unknown; area: number[]; target: HTMLCanvasElement; targetSize: Size; operation: string }[];

    beforeEach(() => {
      draws = [];
      // happy-dom has no canvas and loads no pictures.
      vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockImplementation(function (this: HTMLCanvasElement) {
        const context = {
          canvas: this,
          globalCompositeOperation: "source-over",
          drawImage: (source: unknown, ...area: number[]) => {
            const { canvas: target, globalCompositeOperation: operation } = context;
            draws.push({ source, area, target, targetSize: { width: target.width, height: target.height }, operation });
          },
        };
        // eslint-disable-next-line @typescript-eslint/consistent-type-assertions
        return context as unknown as CanvasRenderingContext2D;
      });
      mockFile(1000, 2000);
    });

    afterEach(() => {
      vi.restoreAllMocks();
    });

    const mockFile = (width: number, height: number) => {
      vi.spyOn(HTMLImageElement.prototype, "naturalWidth", "get").mockReturnValue(width);
      vi.spyOn(HTMLImageElement.prototype, "naturalHeight", "get").mockReturnValue(height);
    };
    const image = (native_width: number, native_height: number, id = "cover-1") =>
      cover({ id, type: "image", filetype: "png", native_width, native_height });
    const getBackdrops = (container: HTMLElement) => Array.from(container.querySelectorAll("canvas"));
    // The backdrop comes after the picture is decoded, which happy-dom answers with a resolved promise.
    const loadPictures = (container: HTMLElement) =>
      act(async () => {
        container.querySelectorAll("img").forEach((picture) => fireEvent.load(picture));
        await Promise.resolve();
      });

    it.each([
      { space: "beside a narrow cover", width: 1000, height: 2000 },
      { space: "above and below a wide cover", width: 3350, height: 1000 },
    ])("fills the space $space with a copy of the picture that is already loaded", async ({ width, height }) => {
      mockFile(width, height);
      const { container } = renderCovers([image(width, height)]);
      expect(getBackdrops(container)).toHaveLength(0);

      await loadPictures(container);

      expect(getBackdrops(container)).toHaveLength(1);
      expect(getBackdrops(container)[0]?.closest("[aria-hidden=true]")).toBeTruthy();
      expect(container.querySelectorAll("img")).toHaveLength(1);
      expect(draws[0]?.source).toBe(container.querySelector("img"));
    });

    // The browser skips pixels in any other step, which turns thin lines in a cover into wide bands beside it.
    it.each([
      { width: 1200, height: 1600 },
      { width: 2731, height: 4096 },
      { width: 4096, height: 4096 },
      { width: 333, height: 500 },
      { width: 20, height: 30 },
    ])("blurs a $width x $height picture in steps of exactly half and double", async ({ width, height }) => {
      mockFile(width, height);
      const { container } = renderCovers([image(1000, 2000)]);

      await loadPictures(container);

      const steps = draws.filter(({ target }) => target !== getBackdrops(container)[0]).map((draw) => draw.targetSize);
      const [firstStep] = steps;
      expect(firstStep?.width).toBeLessThanOrEqual(Math.max(width, 256));
      expect(firstStep?.width).toBeLessThanOrEqual(2048);
      const smallest = steps.reduce((a, b) => (b.width < a.width ? b : a));
      expect(smallest.width).toBe(32);
      steps.slice(1).forEach((step, index) => {
        const previous = steps[index];
        expect([0.5, 1, 2]).toContain(step.width / (previous?.width ?? 0));
        expect(step.height / (previous?.height ?? 0)).toBe(step.width / (previous?.width ?? 0));
      });
    });

    // At the full zoom, a space of a few pixels shows a color from well inside the cover, like a line along its edge.
    it.each([
      { space: "wide", width: 1000, height: 2000, zoom: 1.2 },
      { space: "narrow", width: 1340, height: 640, zoom: 1.175 },
    ])(
      "enlarges the copy $zoom times in a $space space, and cuts it off at the panel",
      async ({ width, height, zoom }) => {
        const { container } = renderCovers([image(width, height)]);

        await loadPictures(container);

        const [backdrop] = getBackdrops(container);
        expect(backdrop?.style.transform).toBe(`scale(${zoom})`);
        expect(backdrop?.parentElement?.className).toContain("overflow-hidden");
      },
    );

    it("keeps the copy only where the corners of the cover are solid", async () => {
      const { container } = renderCovers([image(1000, 2000)]);

      await loadPictures(container);

      const [backdrop] = getBackdrops(container);
      const [copy, ...corners] = draws.filter(({ target }) => target === backdrop);
      expect(copy?.operation).toBe("source-over");
      const wholeBackdrop = [0, 0, backdrop?.width, backdrop?.height];
      expect(corners.map(({ operation, area }) => ({ operation, area }))).toEqual([
        { operation: "destination-in", area: [0, 0, 1, 1, ...wholeBackdrop] },
        { operation: "destination-in", area: [0, 1999, 1, 1, ...wholeBackdrop] },
        { operation: "destination-in", area: [999, 0, 1, 1, ...wholeBackdrop] },
        { operation: "destination-in", area: [999, 1999, 1, 1, ...wholeBackdrop] },
      ]);
    });

    it("paints the backdrop again when a larger file of the cover loads", async () => {
      const { container } = renderCovers([image(1000, 2000)]);
      await loadPictures(container);
      const firstDraws = draws.length;

      await loadPictures(container);

      expect(getBackdrops(container)).toHaveLength(1);
      expect(draws).toHaveLength(2 * firstDraws);
    });

    describe("when a swipe reaches a cover of another shape", () => {
      const covers = [image(1340, 752, "landscape"), image(1000, 2000, "portrait")];
      // The frame takes the shape of the active cover. The test's ResizeObserver never reports it, and the
      // browser's own reports it only after it has painted the frame once.
      const swipeToPortrait = (rerender: (ui: React.ReactElement) => void) => {
        vi.spyOn(HTMLElement.prototype, "clientHeight", "get").mockReturnValue(700);
        rerender(<Covers covers={covers} activeCoverId="portrait" setActiveCoverId={() => {}} />);
      };

      const getCoverId = (backdrop: HTMLElement) => backdrop.closest("[role=tabpanel]")?.id;

      it("fills the new space above and below the first cover at once", async () => {
        const { container, rerender } = renderCovers(covers);
        await loadPictures(container);
        expect(getBackdrops(container).map(getCoverId)).toEqual(["portrait"]);

        swipeToPortrait(rerender);

        const backdrops = getBackdrops(container);
        expect(backdrops.map(getCoverId)).toEqual(["landscape", "portrait"]);
        expect(backdrops.every((backdrop) => draws.some(({ target }) => target === backdrop))).toBe(true);
      });

      it("does not draw a cover whose larger file failed to load, which would throw", async () => {
        const { container, rerender } = renderCovers(covers);
        await loadPictures(container);
        draws = [];
        mockFile(0, 0);

        swipeToPortrait(rerender);

        expect(getBackdrops(container)).toHaveLength(2);
        expect(draws).toHaveLength(0);
      });
    });

    it("adds no backdrop when the cover cannot be decoded", async () => {
      const decode = vi.spyOn(HTMLImageElement.prototype, "decode").mockRejectedValue(new Error("Broken picture"));
      const { container } = renderCovers([image(1000, 2000)]);

      await loadPictures(container);

      expect(decode).toHaveBeenCalledTimes(1);
      expect(getBackdrops(container)).toHaveLength(0);
    });

    it("puts the page background behind the cover, and ends it short of the cover's edges", () => {
      // Read from the markup, because happy-dom drops a background it cannot parse.
      const getMarkup = (letterbox: (Size & { scaleToFill: number; isNarrow: boolean }) | null) =>
        renderToStaticMarkup(
          <ImageCover
            cover={image(1000, 2000)}
            dimensions={{ width: 670, height: 376 }}
            frameIsShaped
            loading="eager"
            letterbox={letterbox}
          />,
        );

      expect(getMarkup({ width: 188, height: 376, scaleToFill: 3.56, isNarrow: true })).toContain(
        "background:linear-gradient(var(--color-background) 0 0) center / 184px 372px no-repeat",
      );
      expect(getMarkup(null)).not.toContain("background");
    });

    it("adds nothing around a cover that fills the frame, and does no work for it", async () => {
      const decode = vi.spyOn(HTMLImageElement.prototype, "decode");
      const { container } = renderCovers([image(1340, 752)]);

      await loadPictures(container);

      expect(getBackdrops(container)).toHaveLength(0);
      expect(decode).not.toHaveBeenCalled();
      expect(draws).toHaveLength(0);
    });
  });
});
