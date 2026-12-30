import * as React from "react";

// The length of the shorter side, in pixels, at which the picture is at its smallest.
const SMALLEST_SIZE = 32;
// Keeps the largest canvas far below the size at which Safari on a phone stops drawing.
const MAX_SCALE = 64;
const ZOOM = 1.2;

// Paints the cover into `target`, blurred by making it very small and then large again: Safari has no blur filter for a
// canvas. A second <img> with a CSS blur leaves a pale rim along the frame, and keeps playing when the cover is a GIF.
const paintBackdrop = (target: HTMLCanvasElement, image: HTMLImageElement) => {
  const { naturalWidth, naturalHeight } = image;
  const shorterSide = Math.min(naturalWidth, naturalHeight);
  const width = Math.round((naturalWidth / shorterSide) * SMALLEST_SIZE);
  const height = Math.round((naturalHeight / shorterSide) * SMALLEST_SIZE);

  let picture: HTMLImageElement | HTMLCanvasElement = image;
  const resize = (scale: number) => {
    const canvas = document.createElement("canvas");
    canvas.width = width * scale;
    canvas.height = height * scale;
    const context = canvas.getContext("2d");
    context?.drawImage(picture, 0, 0, canvas.width, canvas.height);
    picture = canvas;
    return context;
  };

  // Halves exactly, so that every pixel counts. Any other step skips some of them, and thin lines then turn into bands.
  let scale = 1;
  while (scale < MAX_SCALE && SMALLEST_SIZE * scale * 2 <= shorterSide) scale *= 2;
  for (; scale > 1; scale /= 2) resize(scale);
  const smallest = resize(1);
  // Averages each pixel with its neighbors. Without it a round shape comes back with a lumpy edge.
  for (const shift of [0.5, -0.5, 0.5, -0.5]) smallest?.drawImage(smallest.canvas, shift, shift);
  // Enlarges step by step, because the browser draws straight lines between two pixels and one big step shows them.
  for (scale = 2; scale <= 8; scale *= 2) resize(scale);

  target.width = picture.width;
  target.height = picture.height;
  const context = target.getContext("2d");
  if (!context) return;
  const margin = (ZOOM - 1) / 2;
  context.drawImage(
    picture,
    -margin * target.width,
    -margin * target.height,
    ZOOM * target.width,
    ZOOM * target.height,
  );
  // Keeps the backdrop only when all four corners of the cover are solid. Beside a transparent, rounded or cut-out
  // cover the page background stays. No pixels are read, so a cover on the CDN needs no second download with CORS.
  context.globalCompositeOperation = "destination-in";
  for (const x of [0, naturalWidth - 1]) {
    for (const y of [0, naturalHeight - 1]) context.drawImage(image, x, y, 1, 1, 0, 0, target.width, target.height);
  }
};

// Fills the space beside a cover, or above and below it, with a blurred and enlarged copy of the cover.
export const Backdrop = ({ cover }: { cover: { image: HTMLImageElement } }) => {
  const canvasRef = React.useRef<HTMLCanvasElement>(null);

  // Before the browser paints, so that space that appears in the middle of a swipe is filled at once.
  React.useLayoutEffect(() => {
    // A larger file of the cover can fail to load after the first one did, and drawing a broken picture throws.
    if (canvasRef.current && cover.image.naturalWidth > 0) paintBackdrop(canvasRef.current, cover.image);
  }, [cover]);

  return (
    <canvas ref={canvasRef} aria-hidden className="pointer-events-none absolute inset-0 -z-1 size-full object-cover" />
  );
};
