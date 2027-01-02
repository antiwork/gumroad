import * as React from "react";

import { ProductNativeType } from "$app/parsers/product";
import { classNames } from "$app/utils/classNames";

import {
  Books,
  BookStack,
  BoxFront,
  Cart,
  Cat,
  Paw,
  Piece,
  place,
  Plant,
  Puff,
  Rect,
  Screw,
  STAGE,
  Vinyl,
} from "$app/components/Library/WelcomeSceneArt";
import { AT, LANDING, sceneStyles, STEP } from "$app/components/Library/WelcomeSceneMotion";
import { Thumbnail } from "$app/components/Product/Thumbnail";

declare module "react" {
  export interface CSSProperties {
    "--at"?: string;
    "--x"?: number;
    "--y"?: number;
    "--size"?: number;
    "--spin"?: string;
    "--props"?: number;
  }
}

export type WelcomeProduct = { id: string; thumbnail_url: string | null; native_type: ProductNativeType };

// By then the last piece has settled and the cat has had a moment to look at the buyer.
export const SCENE_DURATION_MS = 4_500;

type Pivot = [x: number, y: number];
// Each part turns around the end that leaves the box last.
const FOOT: Pivot = [0.5, 1];
const RIGHT_END: Pivot = [1, 0.5];
const PARTS: { rect: Rect; spin: number; pivot: Pivot }[] = [
  { rect: [48, 42, 13, 398], spin: -20, pivot: FOOT },
  { rect: [323, 42, 13, 398], spin: 10, pivot: FOOT },
  { rect: [60, 418, 264, 10], spin: 90, pivot: RIGHT_END },
  { rect: [60, 318, 264, 10], spin: 90, pivot: RIGHT_END },
  { rect: [60, 136, 264, 10], spin: 90, pivot: RIGHT_END },
  { rect: [40, 30, 304, 12], spin: 90, pivot: RIGHT_END },
];
const SCREWS = [36, 141, 323, 423].flatMap((y): Rect[] => [54.5, 329.5].map((x) => [x - 5, y - 5, 10, 10]));

// What makes the shelves look lived in. More covers leave less room for it.
const PROPS: { covers: [min: number, max: number]; rect: Rect; spin: number; rolls?: boolean; art: React.ReactNode }[] =
  [
    { covers: [1, 2], rect: [70, 342, 76, 76], spin: 340, rolls: true, art: <Vinyl /> },
    { covers: [1, 2], rect: [68, 52, 76, 84], spin: -25, art: <Books /> },
    { covers: [3, 4], rect: [158, 52, 76, 84], spin: -25, art: <Books /> },
    { covers: [1, 6], rect: [254, 46, 56, 90], spin: 18, art: <Plant /> },
    { covers: [1, 5], rect: [168, 376, 80, 42], spin: 14, art: <BookStack /> },
  ];

type Slot = { x: number; shelf: number; size: number };
const HERO: Slot = { x: 114, shelf: 318, size: 156 };
const PAIR: Slot[] = [67, 195].map((x) => ({ x, shelf: 318, size: 118 }));
const SMALL: Slot[] = [68, 155].flatMap((x) => [136, 418].map((shelf) => ({ x, shelf, size: 80 })));
const slotsFor = (count: number) => [...(count === 1 || count === 3 ? [HERO] : PAIR), ...SMALL];

const CART = { left: 46, top: 482, width: 168, coverSize: 86 };
const COVER_BACKS = ["bg-yellow", "bg-purple", "bg-green"];

const ms = (moment: number) => `${moment}ms`;

// Everything but the covers comes out of the box.
const outOfTheBox = (
  [x, y, width, height]: Rect,
  moment: number,
  spin = 0,
  [pivotX, pivotY]: Pivot = [0.5, 0.5],
): React.CSSProperties => ({
  "--at": ms(moment),
  "--x": 328 - x - width * pivotX,
  "--y": 488 - y - height * pivotY,
  "--spin": `${spin}deg`,
  transformOrigin: `${pivotX * 100}% ${pivotY * 100}%`,
});

export const WelcomeScene = ({ products }: { products: WelcomeProduct[] }) => {
  const slots = slotsFor(products.length);
  const step = products.length > 4 ? 130 : 180;
  // In the order they lie on the cart, the front one last. It leaves first and goes to the top shelf, so that no cover
  // flies across one that already stands.
  const covers = products
    .flatMap((product, index) => {
      const slot = slots[index];
      return slot ? [{ product, slot }] : [];
    })
    .sort((a, b) => b.slot.shelf - a.slot.shelf || a.slot.x - b.slot.x)
    .map(({ product, slot }, index, { length }) => {
      const sizeOnCart = length === 1 ? slot.size : CART.coverSize;
      const leftOnCart = CART.left + (CART.width - sizeOnCart) * (length === 1 ? 0.5 : index / (length - 1));
      return {
        product,
        slot,
        at: AT.hop + (length - 1 - index) * step,
        fromCart: {
          "--x": leftOnCart + sizeOnCart / 2 - slot.x - slot.size / 2,
          "--y": CART.top - slot.shelf,
          "--size": sizeOnCart / slot.size,
        },
      };
    });
  const props = PROPS.filter(({ covers: [min, max] }) => min <= products.length && products.length <= max);
  const cartLeaves = ms(AT.hop + (covers.length - 1) * step + 180);
  return (
    <div aria-hidden className="relative w-full">
      <style>{sceneStyles}</style>
      <div className="absolute inset-x-0 top-4/5 h-dvh border-t-2 border-black bg-body" />
      <div
        className="welcome-stage relative mx-auto"
        style={{
          aspectRatio: `${STAGE.width} / ${STAGE.height}`,
          width: "min(100% - 1rem, calc((100dvh - 9rem) * 0.755), 36rem)",
          "--props": props.length,
        }}
      >
        <div className="welcome-box absolute inset-0">
          <Piece rect={[254, 388, 148, 130]}>
            <path d="M28 64L37 52H111L120 64Z" fill="#000" />
          </Piece>
        </div>

        <div className="welcome-case absolute inset-0">
          <Piece rect={[48, 30, 296, 410]} className="welcome-panel">
            <rect x={8} y={8} width={288} height={402} fill="#000" />
            <rect x={6} y={6} width={276} height={392} className="fill-violet dark:fill-pink" />
          </Piece>
          {covers.map(({ product, slot: { x, shelf, size }, at }) => (
            <Puff key={product.id} rect={[x - 20, shelf - 26, size + 40, 26]} at={ms(at + LANDING.hop)} />
          ))}
          {PARTS.map(({ rect, spin, pivot }, index) => (
            <Piece
              key={index}
              rect={rect}
              className="welcome-toss"
              style={outOfTheBox(rect, AT.parts + index * STEP.parts, spin, pivot)}
            >
              <rect
                width={rect[2]}
                height={rect[3]}
                className="fill-white"
                style={{
                  animation: covers
                    .filter(({ slot }) => slot.shelf === rect[1])
                    .map(({ at }) => `welcome-dip 240ms ${ms(at + LANDING.hop)}`)
                    .join(),
                }}
              />
            </Piece>
          ))}
          {SCREWS.map((rect, index) => (
            <Piece
              key={index}
              rect={rect}
              className="welcome-screw"
              style={outOfTheBox(rect, AT.screws + index * STEP.screws)}
            >
              <Screw turned={index * 50} />
            </Piece>
          ))}
        </div>

        <Puff rect={[262, 492, 132, 26]} at={ms(AT.box + 280)} className="dark:stroke-white" />

        <div className="welcome-ride absolute inset-0">
          <Piece rect={[40, 398, 180, 120]} className="welcome-cart" style={{ "--at": cartLeaves }}>
            <Cart />
          </Piece>
          <div className="welcome-load absolute inset-0">
            {covers.map(({ product, slot: { x, shelf, size }, at, fromCart }, index) => (
              <div
                key={product.id}
                className={classNames("welcome-cover", COVER_BACKS[index % COVER_BACKS.length])}
                style={{ ...place([x, shelf - size, size, size]), ...fromCart, "--at": ms(at) }}
              >
                <Thumbnail
                  url={product.thumbnail_url}
                  nativeType={product.native_type}
                  eager
                  className="size-full object-cover"
                />
              </div>
            ))}
          </div>
        </div>

        {props.map(({ rect, spin, rolls, art }, index) => (
          <Piece
            key={index}
            rect={rect}
            className={rolls ? "welcome-record" : "welcome-toss"}
            style={outOfTheBox(rect, AT.emptied - (props.length - index) * STEP.props, spin, rolls ? undefined : FOOT)}
          >
            {art}
          </Piece>
        ))}

        <Piece rect={[298, 388, 60, 76]} className="welcome-cat">
          <Cat />
        </Piece>
        <div className="welcome-box absolute inset-0">
          <Piece rect={[254, 388, 148, 130]}>
            <BoxFront />
          </Piece>
          <Piece rect={[282, 452, 92, 20]} className="welcome-front-flap">
            <path d="M0 0H92L97 20H-5Z" className="fill-orange" />
          </Piece>
          {[300, 341].map((x, index) => (
            <Piece
              key={x}
              rect={[x, 449, 15, 15]}
              className="welcome-paw"
              style={{ "--at": ms(AT.cat - 130 + index * 60) }}
            >
              <Paw />
            </Piece>
          ))}
        </div>
      </div>
    </div>
  );
};
