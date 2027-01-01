import * as React from "react";

import { AssetPreview } from "$app/parsers/product";

import { DEFAULT_IMAGE_WIDTH } from "./";
import { Backdrop } from "./Backdrop";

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
  // The size of a cover that leaves space in its panel, how much larger the panel is, and whether the space is on the left
  // and right; null when it fills the panel.
  letterbox: { width: number; height: number; scaleToFill: number; isNarrow: boolean } | null;
};
const Image = ({ cover, dimensions, frameIsShaped, productName, loading, letterbox }: Props) => {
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
        // The page background, so that see-through parts inside the cover do not show the backdrop. Two pixels short of
        // each edge, or rounding leaves a hairline of it around the cover. It also keeps the cover sharp: Chrome puts a
        // picture on top of a canvas in a layer of its own, and softens it when there is nothing else in that layer.
        style={
          letterbox
            ? {
                background: `linear-gradient(var(--color-background) 0 0) center / ${letterbox.width - 4}px ${letterbox.height - 4}px no-repeat`,
              }
            : undefined
        }
        src={dimensions == null || dimensions.width > DEFAULT_IMAGE_WIDTH ? cover.original_url : cover.url}
        // Unlike a thumbnail, a product-page cover is the primary content rather than decoration
        // beside a heading, so it carries the name. Falls back to empty where there is no product
        // context to name — the editor preview — because an unnamed img is announced by its filename.
        alt={productName ?? ""}
        itemProp="image"
        loading={loading}
        onLoad={({ currentTarget: image }) => {
          const addBackdrop = () => setLoadedCover({ image });
          // The browser can show the cover itself once it is decoded. Drawing the backdrop before that would hold it up.
          if (letterbox) image.decode().then(addBackdrop, () => {});
          else addBackdrop();
        }}
      />
      {loadedCover && letterbox ? (
        <Backdrop cover={loadedCover} scaleToFill={letterbox.scaleToFill} isNarrow={letterbox.isNarrow} />
      ) : null}
    </>
  );
};

export { Image };
