import { describe, expect, it } from "vitest";

import { parseImageDimensionsFromHeader, readImageDimensionsFromHeader } from "$app/utils/imageHeaderDimensions";

const pngBytes = (width: number, height: number): Uint8Array<ArrayBuffer> => {
  const bytes = new Uint8Array(33);
  bytes.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], 0);
  bytes.set([0x00, 0x00, 0x00, 0x0d], 8);
  bytes.set([0x49, 0x48, 0x44, 0x52], 12); // IHDR
  new DataView(bytes.buffer).setUint32(16, width);
  new DataView(bytes.buffer).setUint32(20, height);
  return bytes;
};

const jpegBytes = (width: number, height: number, paddingBytes = 0): Uint8Array => {
  // SOI, an APP1 segment to push the frame header past offset 10, then SOF0.
  const app1Length = 2 + paddingBytes;
  const bytes = new Uint8Array(2 + 2 + app1Length + 2 + 15);
  let offset = 0;
  bytes.set([0xff, 0xd8], offset);
  offset += 2;
  bytes.set([0xff, 0xe1, app1Length >> 8, app1Length & 0xff], offset);
  offset += 4 + paddingBytes;
  bytes.set([0xff, 0xc0, 0x00, 0x11, 0x08], offset);
  const view = new DataView(bytes.buffer);
  view.setUint16(offset + 5, height);
  view.setUint16(offset + 7, width);
  return bytes;
};

const webpLossyBytes = (width: number, height: number): Uint8Array => {
  const bytes = new Uint8Array(30);
  bytes.set([0x52, 0x49, 0x46, 0x46], 0); // RIFF
  bytes.set([0x57, 0x45, 0x42, 0x50], 8); // WEBP
  bytes.set([0x56, 0x50, 0x38, 0x20], 12); // "VP8 "
  bytes.set([0x9d, 0x01, 0x2a], 23);
  const view = new DataView(bytes.buffer);
  view.setUint16(26, width, true);
  view.setUint16(28, height, true);
  return bytes;
};

describe("parseImageDimensionsFromHeader", () => {
  it("reads a PNG's IHDR size", () => {
    expect(parseImageDimensionsFromHeader(pngBytes(1280, 720))).toEqual({ width: 1280, height: 720 });
  });

  it("reads a JPEG's frame-header size when it sits behind a large segment", () => {
    expect(parseImageDimensionsFromHeader(jpegBytes(4000, 3000, 60_000))).toEqual({ width: 4000, height: 3000 });
  });

  it("reads a lossy WebP's size", () => {
    expect(parseImageDimensionsFromHeader(webpLossyBytes(1280, 720))).toEqual({ width: 1280, height: 720 });
  });

  it("returns null for bytes that are not a JPEG, PNG or WebP", () => {
    expect(parseImageDimensionsFromHeader(new Uint8Array(0))).toBeNull();
    expect(parseImageDimensionsFromHeader(new TextEncoder().encode("not an image at all, just some text"))).toBeNull();
    const truncatedPng = pngBytes(1280, 720).subarray(0, 18);
    expect(parseImageDimensionsFromHeader(truncatedPng)).toBeNull();
  });
});

describe("readImageDimensionsFromHeader", () => {
  it("reads only the front of a large file", async () => {
    const head = pngBytes(4096, 2160);
    const file = new File([head, new Uint8Array(2_000_000)], "big.png", { type: "image/png" });
    expect(await readImageDimensionsFromHeader(file)).toEqual({ width: 4096, height: 2160 });
  });
});
