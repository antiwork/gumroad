// Reads the pixel size of a JPEG, PNG or WebP file out of its header, without
// decoding the pixels. The browser decode (`createImageBitmap` / `<img>`) fails on
// files that are perfectly valid images (a 40 KB 1280x720 PNG was the reported
// case, antiwork/gumroad-private#5503), so one that only needs the size should
// read the header and leave the decode to the files that must be re-encoded.
// Returns null when the bytes are not one of the three shapes below, so the
// caller can fall back to a decode.

export type ImageDimensions = { height: number; width: number };

// A JPEG frame header can sit behind large EXIF/ICC segments, so read a
// generous slice rather than the minimum.
const HEADER_SLICE_BYTES = 512 * 1024;

const PNG_SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

const ascii = (view: DataView, offset: number, length: number): string => {
  if (offset + length > view.byteLength) return "";
  let text = "";
  for (let index = 0; index < length; index++) text += String.fromCharCode(view.getUint8(offset + index));
  return text;
};

const dimensions = (width: number, height: number): ImageDimensions | null =>
  width > 0 && height > 0 ? { width, height } : null;

const parsePng = (view: DataView): ImageDimensions | null => {
  if (view.byteLength < 24) return null;
  const signatureMatches = PNG_SIGNATURE.every((byte, index) => view.getUint8(index) === byte);
  if (!signatureMatches || ascii(view, 12, 4) !== "IHDR") return null;
  return dimensions(view.getUint32(16), view.getUint32(20));
};

const parseJpeg = (view: DataView): ImageDimensions | null => {
  if (view.byteLength < 4 || view.getUint8(0) !== 0xff || view.getUint8(1) !== 0xd8) return null;
  let offset = 2;
  while (offset + 4 <= view.byteLength) {
    if (view.getUint8(offset) !== 0xff) {
      offset += 1;
      continue;
    }
    const marker = view.getUint8(offset + 1);
    // Fill bytes are 0xFF too; skip them and read the marker that follows.
    if (marker === 0xff) {
      offset += 1;
      continue;
    }
    // Standalone markers carry no length: TEM, RST0-RST7, SOI, EOI.
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd9)) {
      offset += 2;
      continue;
    }
    // SOF0-SOF15 minus DHT (C4), JPG (C8) and DAC (CC) carry the frame size.
    const isFrameHeader = marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc;
    if (isFrameHeader) {
      // length(2) precision(1) height(2) width(2)
      if (offset + 9 > view.byteLength) return null;
      return dimensions(view.getUint16(offset + 7), view.getUint16(offset + 5));
    }
    const segmentLength = view.getUint16(offset + 2);
    if (segmentLength < 2) return null;
    offset += 2 + segmentLength;
  }
  return null;
};

const parseWebp = (view: DataView): ImageDimensions | null => {
  if (view.byteLength < 30 || ascii(view, 0, 4) !== "RIFF" || ascii(view, 8, 4) !== "WEBP") return null;
  const chunk = ascii(view, 12, 4);
  if (chunk === "VP8X") {
    // The canvas size is stored as the real size minus one, little-endian.
    return dimensions(
      view.getUint8(24) + (view.getUint8(25) << 8) + (view.getUint8(26) << 16) + 1,
      view.getUint8(27) + (view.getUint8(28) << 8) + (view.getUint8(29) << 16) + 1,
    );
  }
  if (chunk === "VP8 ") {
    if (view.getUint8(23) !== 0x9d || view.getUint8(24) !== 0x01 || view.getUint8(25) !== 0x2a) return null;
    return dimensions(view.getUint16(26, true) & 0x3fff, view.getUint16(28, true) & 0x3fff);
  }
  if (chunk === "VP8L") {
    if (view.getUint8(20) !== 0x2f) return null;
    const bits = view.getUint32(21, true);
    return dimensions((bits & 0x3fff) + 1, ((bits >> 14) & 0x3fff) + 1);
  }
  return null;
};

export const parseImageDimensionsFromHeader = (bytes: Uint8Array): ImageDimensions | null => {
  if (bytes.byteLength < 24) return null;
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  return parsePng(view) ?? parseJpeg(view) ?? parseWebp(view);
};

export const readImageDimensionsFromHeader = async (file: Blob): Promise<ImageDimensions | null> => {
  if (typeof file.slice !== "function" || typeof file.arrayBuffer !== "function") return null;
  const header = file.slice(0, Math.min(file.size, HEADER_SLICE_BYTES));
  return parseImageDimensionsFromHeader(new Uint8Array(await header.arrayBuffer()));
};
