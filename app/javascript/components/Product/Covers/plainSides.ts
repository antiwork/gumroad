// How far the sides of a cover can be from a single color, on average and out of 255, and still count as that color.
// JPEG noise and a small shape that touches the edge stay below it.
const MAX_DEVIATION = 8;

const createCanvas = (width: number, height: number) => {
  const canvas = document.createElement("canvas");
  canvas.width = width;
  canvas.height = height;
  return canvas;
};

const getGray = (value: number) => `rgb(${value}, ${value}, ${value})`;

// Paints a color or a stretched picture over the whole canvas.
const paint = (canvas: HTMLCanvasElement, operation: GlobalCompositeOperation, source: string | HTMLCanvasElement) => {
  const context = canvas.getContext("2d");
  if (!context) return;
  context.globalCompositeOperation = operation;
  if (typeof source === "string") {
    context.fillStyle = source;
    context.fillRect(0, 0, canvas.width, canvas.height);
  } else {
    context.drawImage(source, 0, 0, canvas.width, canvas.height);
  }
};

const transpose = (picture: HTMLCanvasElement) => {
  const canvas = createCanvas(picture.height, picture.width);
  const context = canvas.getContext("2d");
  context?.setTransform(0, 1, 1, 0, 0, 0);
  context?.drawImage(picture, 0, 0);
  return canvas;
};

// Averages all rows into one, by halves, because the browser skips pixels in a larger step.
const averageRows = (picture: HTMLCanvasElement, width: number) => {
  let average = picture;
  while (average.height > 1) {
    const half = createCanvas(width, Math.ceil(average.height / 2));
    paint(half, "source-over", average);
    average = half;
  }
  return average;
};

// Keeps only the colors of the left and right side, half and half, when each side is a single color. Otherwise returns the
// cover unchanged. Blend modes make that choice, because the page cannot read the pixels of a cover on the CDN without a
// second download with CORS.
const flattenLeftAndRight = (cover: HTMLCanvasElement) => {
  const { width, height } = cover;
  const sides = createCanvas(2, height);
  // The second column from each edge, because many exports leave a thin line along the first one.
  [1, width - 2].forEach((column, side) =>
    sides.getContext("2d")?.drawImage(cover, column, 0, 1, height, side, 0, 1, height),
  );

  // The color of a side is the median of its three thirds. A shape that touches the edge would tint an average.
  const third = Math.floor(height / 3);
  const getThird = (index: number) => {
    const canvas = createCanvas(2, third);
    canvas.getContext("2d")?.drawImage(sides, 0, -index * third);
    return canvas;
  };
  const darkest = getThird(0);
  paint(darkest, "darken", getThird(1));
  const median = getThird(0);
  paint(median, "lighten", getThird(1));
  paint(median, "darken", getThird(2));
  paint(median, "lighten", darkest);
  const colors = averageRows(median, 2);

  paint(sides, "difference", colors);
  // Doubled, because each half of the average rounds, and browsers do not all round the same way.
  paint(sides, "lighter", sides);
  const deviation = averageRows(sides, 1);
  paint(deviation, "saturation", "black");
  // Everything from the limit up becomes white, and then everything else black.
  paint(deviation, "lighter", getGray(255 - 2 * MAX_DEVIATION));
  paint(deviation, "color-burn", getGray(1));

  const result = createCanvas(width, height);
  const context = result.getContext("2d");
  if (context) context.imageSmoothingEnabled = false;
  paint(result, "source-over", cover);
  paint(result, "multiply", deviation);
  paint(deviation, "difference", "white");
  paint(colors, "multiply", deviation);
  paint(result, "lighter", colors);
  // The steps above also fill the holes of a cover that is see-through inside.
  paint(result, "destination-in", cover);
  return result;
};

// The same for the two sides that have empty space next to them: left and right for a cover that is narrower than its
// panel, or else top and bottom.
export const flattenPlainSides = (cover: HTMLCanvasElement, isNarrow: boolean) =>
  isNarrow ? flattenLeftAndRight(cover) : transpose(flattenLeftAndRight(transpose(cover)));
