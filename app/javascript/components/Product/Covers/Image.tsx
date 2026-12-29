import * as React from "react";

import { AssetPreview } from "$app/parsers/product";

import { DEFAULT_IMAGE_WIDTH } from "./";
import { type BarSide, EdgeBar } from "./EdgeBar";

type Props = {
  cover: AssetPreview;
  dimensions: { height: number; width: number } | null;
  // See Covers/Video: `max-h-full` only bounds anything inside a frame with a definite
  // height, and only a shaped frame has one.
  frameIsShaped: boolean;
  productName?: string | undefined;
  // Covers past the first are usually off-screen: the carousel is a horizontal snap
  // track, so with a 15-cover gallery the browser would otherwise fetch every one on
  // page load. The first stays eager because it is what the buyer lands on.
  loading: "eager" | "lazy";
  // The empty space the cover leaves in its panel; null when it fills the panel.
  bars: { sides: readonly BarSide[]; size: number; length: number } | null;
};
const Image = ({ cover, dimensions, frameIsShaped, productName, loading, bars }: Props) => {
  const [loadedCover, setLoadedCover] = React.useState<{ image: HTMLImageElement } | null>(null);

  return (
    <>
      <img
        // `w-full` alone derives the height from the width, which overflows a frame whose
        // height is capped — a tall poster or phone screenshot would be cropped top and
        // bottom. Bounding the height too, with `object-contain`, lets the image shrink to
        // fit the frame in whichever axis runs out first while keeping its proportions.
        // Landscape covers are unaffected: their height was already the shorter side.
        className={frameIsShaped ? "max-h-full w-full object-contain" : "w-full"}
        // On top of a canvas the picture gets a layer of its own in Chrome, and a layer that holds nothing but one picture
        // is scaled as a whole: the cover gets softer and its first or last row takes some of the color behind it. This
        // background is too faint to change a pixel, but with it Chrome draws the cover the same as without the bars.
        // It has to be `color()`: Chrome rounds an `rgb()` this faint to fully transparent, and then draws no background.
        style={bars ? { backgroundColor: "color(srgb 0 0 0 / 0.001)" } : undefined}
        src={dimensions == null || dimensions.width > DEFAULT_IMAGE_WIDTH ? cover.original_url : cover.url}
        // Unlike a thumbnail, a product-page cover is the primary content rather than decoration
        // beside a heading, so it carries the name. Falls back to empty where there is no product
        // context to name — the editor preview — because an unnamed img is announced by its filename.
        alt={productName ?? ""}
        itemProp="image"
        loading={loading}
        onLoad={({ currentTarget: image }) => {
          const addBars = () => setLoadedCover({ image });
          // The browser can show the cover itself once it is decoded. Drawing the bars before that would hold it up.
          if (bars) image.decode().then(addBars, () => {});
          else addBars();
        }}
      />
      {loadedCover && bars
        ? bars.sides.map((side) => (
            <EdgeBar key={side} cover={loadedCover} side={side} size={bars.size} length={bars.length} />
          ))
        : null}
    </>
  );
};

export { Image };
