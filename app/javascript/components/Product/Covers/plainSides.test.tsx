// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { Covers } from "$app/components/Product/Covers";

type Color = [red: number, green: number, blue: number, alpha?: number];
type GetColor = (x: number, y: number) => Color;
// The red, green, blue and alpha of every pixel, with the colors multiplied by the alpha, as a browser keeps them.
type Picture = { width: number; height: number; values: Uint8ClampedArray };

const createPicture = (width: number, height: number, getColor: GetColor = () => [0, 0, 0, 0]): Picture => {
  const values = new Uint8ClampedArray(width * height * 4);
  for (let index = 0; index < width * height; index++) {
    const [red, green, blue, alpha = 1] = getColor(index % width, Math.floor(index / width));
    values.set([red * alpha, green * alpha, blue * alpha, 255 * alpha], index * 4);
  }
  return { width, height, values };
};

// One channel of two colors, by the specification "Compositing and Blending".
const BLEND_MODES: Partial<Record<GlobalCompositeOperation, (below: number, above: number, gray: number) => number>> = {
  "source-over": (_, above) => above,
  darken: (below, above) => Math.min(below, above),
  lighten: (below, above) => Math.max(below, above),
  difference: (below, above) => Math.abs(below - above),
  multiply: (below, above) => below * above,
  "color-burn": (below, above) => (below === 1 ? 1 : Math.max(0, 1 - (1 - below) / above)),
  // Only right for a gray above.
  saturation: (_below, _above, gray) => gray,
};

// happy-dom has no canvas. This one does what the backdrop needs.
class FakeContext {
  picture: Picture;
  globalCompositeOperation: GlobalCompositeOperation = "source-over";
  imageSmoothingEnabled = true;
  fillStyle = "";
  private isTransposed = false;

  constructor({ width, height }: HTMLCanvasElement) {
    this.picture = createPicture(width, height);
  }

  setTransform(...matrix: number[]) {
    this.isTransposed = matrix.join() === "0,1,1,0,0,0";
  }

  fillRect(...area: number[]) {
    const gray = { black: 0, white: 255 }[this.fillStyle] ?? parseInt(this.fillStyle.replace("rgb(", ""), 10);
    this.draw(
      createPicture(1, 1, () => [gray, gray, gray]),
      area,
    );
  }

  drawImage(source: HTMLImageElement | HTMLCanvasElement, ...area: number[]) {
    this.draw(source instanceof HTMLCanvasElement ? getContext(source).picture : file, area);
  }

  private draw(source: Picture, area: number[]) {
    const [left = 0, top = 0, width = 0, height = 0, toLeft = 0, toTop = 0, toWidth = width, toHeight = height] =
      area.length === 8 ? area : [0, 0, source.width, source.height, ...area];
    const { picture, isTransposed, globalCompositeOperation: operation } = this;
    const [columnCount, rowCount] = isTransposed ? [picture.height, picture.width] : [picture.width, picture.height];
    const columns = this.getSamples(columnCount, left, width, toLeft, toWidth);
    const rows = this.getSamples(rowCount, top, height, toTop, toHeight);
    const blend = BLEND_MODES[operation];
    // A copy, because a canvas can draw itself.
    const values = picture.values.slice();

    rows.forEach((row, y) => {
      columns.forEach((column, x) => {
        const mixColumns = (line: number, channel: number) => {
          const start = line * source.width;
          const first = source.values[(start + column.first) * 4 + channel] ?? 0;
          const second = source.values[(start + column.second) * 4 + channel] ?? 0;
          return first + (second - first) * column.weight;
        };
        const getAbove = (channel: number) => {
          const first = mixColumns(row.first, channel);
          const mixed = first + (mixColumns(row.second, channel) - first) * row.weight;
          return (mixed / 255) * row.coverage * column.coverage;
        };
        const start = (isTransposed ? x * picture.width + y : y * picture.width + x) * 4;
        const getBelow = (channel: number) => (picture.values[start + channel] ?? 0) / 255;
        const gray = getBelow(0) * 0.3 + getBelow(1) * 0.59 + getBelow(2) * 0.11;
        const alphaAbove = getAbove(3);
        const alphaBelow = getBelow(3);

        const composite = (below: number, above: number, isAlpha: boolean) => {
          if (operation === "destination-in") return below * alphaAbove;
          if (operation === "lighter") return below + above;
          if (!blend) throw new Error(`This canvas does not know ${operation}`);
          const blended = isAlpha ? 1 : blend(below / alphaBelow || 0, above / alphaAbove || 0, gray / alphaBelow || 0);
          return above * (1 - alphaBelow) + below * (1 - alphaAbove) + alphaAbove * alphaBelow * blended;
        };
        for (let channel = 0; channel < 4; channel++)
          values[start + channel] = 255 * composite(getBelow(channel), getAbove(channel), channel === 3);
      });
    });
    this.picture = { ...picture, values };
  }

  // The two pixels of the source that each pixel of a row or column mixes, and how much of the pixel the source covers.
  private getSamples(count: number, from: number, length: number, to: number, toLength: number) {
    return Array.from({ length: count }, (_, index) => {
      const center = from + ((index + 0.5 - to) * length) / toLength;
      const position = this.imageSmoothingEnabled ? center - 0.5 : Math.floor(center);
      const clamped = Math.max(from, Math.min(from + length - 1, position));
      const first = Math.floor(clamped);
      const coverage = Math.max(0, Math.min(index + 1, to + toLength) - Math.max(index, to));
      return { first, second: Math.ceil(clamped), weight: clamped - first, coverage };
    });
  }
}

const contexts = new WeakMap<HTMLCanvasElement, FakeContext>();
const getContext = (canvas: HTMLCanvasElement) => {
  const context = contexts.get(canvas) ?? new FakeContext(canvas);
  contexts.set(canvas, context);
  return context;
};
let file = createPicture(1, 1);

const WHITE: Color = [255, 255, 255];
const CREAM: Color = [240, 226, 200];
const NAVY: Color = [20, 30, 80];
// Has as much blue as navy, so that these two are the same in one channel.
const OLIVE: Color = [160, 150, 80];
const RED: Color = [200, 40, 30];
const CLEAR: Color = [0, 0, 0, 0];

describe("the color of the space around an image cover", () => {
  beforeEach(() => {
    // happy-dom does no layout, so a cover gets the size of its frame from here.
    vi.stubGlobal(
      "ResizeObserver",
      class {
        constructor(private callback: () => void) {}
        observe() {
          this.callback();
        }
        disconnect() {}
      },
    );
    vi.spyOn(HTMLElement.prototype, "clientWidth", "get").mockReturnValue(670);
    vi.spyOn(HTMLElement.prototype, "clientHeight", "get").mockReturnValue(376);
    vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockImplementation(function (this: HTMLCanvasElement) {
      // eslint-disable-next-line @typescript-eslint/consistent-type-assertions
      return getContext(this) as unknown as CanvasRenderingContext2D;
    });
  });

  afterEach(() => {
    cleanup();
    vi.restoreAllMocks();
    vi.unstubAllGlobals();
  });

  // Shows a cover and returns the backdrop behind it.
  const paintBackdrop = async (width: number, height: number, getColor: GetColor) => {
    file = createPicture(width, height, getColor);
    vi.spyOn(HTMLImageElement.prototype, "naturalWidth", "get").mockReturnValue(width);
    vi.spyOn(HTMLImageElement.prototype, "naturalHeight", "get").mockReturnValue(height);
    const cover = {
      type: "image" as const,
      filetype: "png",
      id: "cover",
      url: "https://example.test/cover.png",
      original_url: "https://example.test/cover.png",
      thumbnail: null,
      width,
      height,
      native_width: width,
      native_height: height,
    };
    const { container } = render(<Covers covers={[cover]} activeCoverId="cover" setActiveCoverId={() => {}} />);
    await act(async () => {
      container.querySelectorAll("img").forEach((image) => fireEvent.load(image));
      await Promise.resolve();
    });
    const canvas = container.querySelector("canvas");
    if (!canvas) throw new Error("The cover has no backdrop");
    return getContext(canvas).picture;
  };

  // A narrow cover with a red picture between its two sides. A blurred copy shows that red in the space.
  const betweenSides =
    (getSide: GetColor): GetColor =>
    (x, y) =>
      x < 40 || x >= 216 ? getSide(x, y) : RED;

  // Places in the space left and right of a narrow cover, away from where two colors of the covers below meet.
  const BESIDE = [8, 75, 180, 247].flatMap((x) => [20, 115, 205, 300].map((y) => ({ x, y })));
  const ABOVE_AND_BELOW = BESIDE.map(({ x, y }) => ({ x: y, y: x }));

  // How far the backdrop is from the expected colors at most, out of 255.
  const getDifference = ({ width, values }: Picture, getExpected: GetColor, places = BESIDE) =>
    Math.max(
      ...places.flatMap(({ x, y }) =>
        getExpected(x, y).map((value = 0, channel) => Math.abs(value - (values[(y * width + x) * 4 + channel] ?? 0))),
      ),
    );

  it("continues a white background without a trace of the picture on it", async () => {
    const backdrop = await paintBackdrop(
      256,
      320,
      betweenSides(() => WHITE),
    );

    expect(getDifference(backdrop, () => WHITE)).toBe(0);
  });

  it("continues each side in its own color", async () => {
    const getSide: GetColor = (x) => (x < 128 ? CREAM : NAVY);

    const backdrop = await paintBackdrop(256, 320, betweenSides(getSide));

    expect(getDifference(backdrop, getSide)).toBe(0);
  });

  it.each<{ detail: string; getSide: GetColor }>([
    {
      detail: "JPEG noise",
      getSide: (x, y) => [240 + ((x * 31 + y * 17) % 7) - 3, 226 + ((x * 17 + y * 31) % 7) - 3, 200],
    },
    {
      detail: "a paper texture",
      getSide: (x, y) => [240 + ((x * 31 + y * 17) % 23) - 11, 226 + ((x * 17 + y * 31) % 23) - 11, 200],
    },
    { detail: "a thin line along the edge", getSide: (x) => (x === 0 || x === 255 ? NAVY : CREAM) },
    {
      detail: "a small shape that touches the edge",
      getSide: (x, y) => (x < 128 && y >= 100 && y < 116 ? NAVY : CREAM),
    },
  ])("sees one color in a side with $detail", async ({ getSide }) => {
    const backdrop = await paintBackdrop(256, 320, betweenSides(getSide));

    expect(getDifference(backdrop, () => CREAM)).toBeLessThanOrEqual(2);
  });

  it.each<{ sides: string; getSide: GetColor }>([
    { sides: "two colors, one above the other", getSide: (_, y) => (y < 160 ? NAVY : OLIVE) },
    { sides: "a colored bar at the top", getSide: (_, y) => (y < 64 ? NAVY : CREAM) },
    { sides: "a color that fades", getSide: (_, y) => [245 - y / 7, 245 - y / 7, 245 - y / 7] },
    { sides: "one color on the left only", getSide: (x, y) => (x < 128 ? CREAM : y < 160 ? NAVY : OLIVE) },
  ])("keeps the blurred copy of a cover with $sides", async ({ getSide }) => {
    const backdrop = await paintBackdrop(256, 320, betweenSides(getSide));

    expect(getDifference(backdrop, betweenSides(getSide))).toBeLessThanOrEqual(2);
  });

  it("continues the top and bottom of a cover that has the space there", async () => {
    const getSide: GetColor = (_, y) => (y < 128 ? CREAM : NAVY);

    const backdrop = await paintBackdrop(512, 256, (x, y) => (y < 40 || y >= 216 ? getSide(x, y) : RED));

    expect(getDifference(backdrop, getSide, ABOVE_AND_BELOW)).toBe(0);
  });

  it("adds no color beside a transparent cover", async () => {
    const { values } = await paintBackdrop(
      256,
      320,
      betweenSides(() => CLEAR),
    );

    expect(values.every((value) => value === 0)).toBe(true);
  });

  it("puts no color behind a see-through part inside a cover with a blurred copy", async () => {
    const { width, values } = await paintBackdrop(256, 320, (x, y) =>
      x >= 88 && x < 168 && y >= 120 && y < 200 ? CLEAR : y < 160 ? NAVY : CREAM,
    );

    expect(values[(160 * width + 128) * 4 + 3]).toBeLessThan(10);
  });
});
