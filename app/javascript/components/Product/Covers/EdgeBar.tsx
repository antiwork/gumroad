import * as React from "react";

import { assertDefined } from "$app/utils/assert";

export type BarSide = "left" | "right" | "top" | "bottom";

// Only the outermost sliver: a border line or a letter a little further in is not part of the ground.
const EDGE_SHARE = 0.008;
const LINE_LENGTH = 512;

// Paints the colors along one edge of the cover into `target`, one pixel thick, for CSS to stretch over the bar.
// Nothing reads the pixels back, so a cover on the CDN needs no second download with CORS headers.
const paintEdge = (target: HTMLCanvasElement, image: HTMLImageElement, side: BarSide, parts: number) => {
  const isVertical = side === "left" || side === "right";
  const isFarSide = side === "right" || side === "bottom";
  const { naturalWidth, naturalHeight } = image;
  const [coverDepth, coverLength] = isVertical ? [naturalWidth, naturalHeight] : [naturalHeight, naturalWidth];

  const getRect = (across: number, along: number, depth: number, length: number): [number, number, number, number] =>
    isVertical ? [across, along, depth, length] : [along, across, length, depth];
  const getEdge = (depth: number, along: number, length: number) =>
    getRect(isFarSide ? coverDepth - depth : 0, along, depth, length);
  const startLine = (canvas: HTMLCanvasElement, length: number) => {
    // Setting the size also clears what an earlier paint left.
    [, , canvas.width, canvas.height] = getRect(0, 0, 1, length);
    return assertDefined(canvas.getContext("2d"));
  };

  let length = LINE_LENGTH;
  let line = document.createElement("canvas");
  const context = startLine(line, length);
  // A wide bar takes its colors from the outer quarters only. A shape or a line of text that touches
  // the edge between them would tint the whole bar.
  const reach = parts > 2 ? coverLength / 2 : coverLength / 4;
  const depth = Math.max(1, coverDepth * EDGE_SHARE);
  context.drawImage(image, ...getEdge(depth, 0, reach), ...getRect(0, 0, 1, length / 2));
  context.drawImage(image, ...getEdge(depth, coverLength - reach, reach), ...getRect(0, length / 2, 1, length / 2));
  // Keeps the bar only where both corners of the edge are solid. Beside a rounded or cut-out corner the
  // frame would show through as a notch between the cover and its bar.
  context.globalCompositeOperation = "destination-in";
  context.drawImage(image, ...getEdge(1, 0, 1), 0, 0, line.width, line.height);
  context.drawImage(image, ...getEdge(1, coverLength - 1, 1), 0, 0, line.width, line.height);

  const resizeLine = (newLength: number) => {
    const resized = document.createElement("canvas");
    startLine(resized, newLength).drawImage(line, 0, 0, resized.width, resized.height);
    line = resized;
    length = newLength;
  };
  // Halving gives a true average in every browser. One big step skips pixels, so a letter at the
  // edge would tint its part of the bar or not count at all, by luck.
  while (length > parts) resizeLine(length / 2);
  // Doubling back up makes the gradient. Safari shows steps when CSS stretches two pixels over the whole bar.
  while (length < 64) resizeLine(length * 2);
  startLine(target, length).drawImage(line, 0, 0);
};

// Fills the empty bar beside a cover with the colors of the cover's own edge, as one soft gradient.
// A transparent edge stays transparent.
export const EdgeBar = ({
  cover,
  side,
  size,
  length,
}: {
  // A new object for every `load`, so that a picture that loads again is painted again.
  cover: { image: HTMLImageElement };
  side: BarSide;
  size: number;
  length: number;
}) => {
  const canvasRef = React.useRef<HTMLCanvasElement>(null);
  // The edge is averaged in parts that are at least as long as the bar is wide. Fewer parts make a narrow bar
  // stand out from the cover beside it, and more of them pull shapes at the edge out into streaks.
  const parts = Math.max(2, 2 ** Math.floor(Math.log2(length / size)));

  React.useEffect(() => {
    let isCurrent = true;
    // Safari can fire `load` before the picture is decoded, and drawing it then gives an empty bar.
    cover.image.decode().then(
      () => {
        if (isCurrent && canvasRef.current) paintEdge(canvasRef.current, cover.image, side, parts);
      },
      // The bar stays empty, or a new `src` is on its way with a `load` of its own.
      () => {},
    );
    return () => {
      isCurrent = false;
    };
  }, [cover, side, parts]);

  // Reaches two pixels under the cover, so that rounding leaves no hairline between the two.
  const thickness = size + 2;
  return (
    <canvas
      ref={canvasRef}
      aria-hidden
      className="pointer-events-none absolute -z-1"
      style={
        side === "left" || side === "right"
          ? { [side]: 0, top: 0, width: thickness, height: "100%" }
          : { [side]: 0, left: 0, width: "100%", height: thickness }
      }
    />
  );
};
