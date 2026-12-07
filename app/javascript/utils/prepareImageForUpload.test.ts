// @vitest-environment happy-dom
import { afterEach, describe, expect, it, vi } from "vitest";

import { isLikelyImageFile, prepareImageForUpload, heicDecodingLikely } from "$app/utils/prepareImageForUpload";
import { installFileDropNavigationGuard } from "$app/utils/preventFileDropNavigation";

const pngBytes = (width: number, height: number): Uint8Array<ArrayBuffer> => {
  const bytes = new Uint8Array(33);
  bytes.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], 0);
  bytes.set([0x00, 0x00, 0x00, 0x0d], 8);
  bytes.set([0x49, 0x48, 0x44, 0x52], 12); // IHDR
  const view = new DataView(bytes.buffer);
  view.setUint32(16, width);
  view.setUint32(20, height);
  return bytes;
};

describe("isLikelyImageFile", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it("treats HEIC as an image only when the browser can decode it", () => {
    vi.stubGlobal("navigator", {
      userAgent:
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
    });
    expect(heicDecodingLikely()).toBe(true);
    expect(isLikelyImageFile(new File([""], "photo.HEIC"))).toBe(true);
    vi.stubGlobal("navigator", {
      userAgent:
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
    });
    expect(heicDecodingLikely()).toBe(false);
    expect(isLikelyImageFile(new File([""], "photo.HEIC"))).toBe(false);
    expect(isLikelyImageFile(new File([""], "shot.avif"))).toBe(true);
    expect(isLikelyImageFile(new File([""], "notes.pdf", { type: "application/pdf" }))).toBe(false);
    expect(isLikelyImageFile(new File(["<svg></svg>"], "logo.svg", { type: "image/svg+xml" }))).toBe(false);
  });
});

describe("prepareImageForUpload", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
    vi.restoreAllMocks();
  });

  it("leaves a small JPEG alone", async () => {
    const file = new File(["jpeg-bytes"], "cover.jpg", { type: "image/jpeg" });
    const close = vi.fn();
    vi.stubGlobal(
      "createImageBitmap",
      vi.fn(() => Promise.resolve({ width: 800, height: 600, close })),
    );

    const result = await prepareImageForUpload(file, { maxBytes: 5 * 1024 * 1024 });

    expect(result).toBe(file);
    expect(close).toHaveBeenCalled();
  });

  // antiwork/gumroad-private#5503: a right-sized PNG the browser cannot decode
  // must go up untouched instead of failing before the request is made.
  it("keeps a PNG the browser cannot decode when its header says it needs no conversion", async () => {
    const file = new File([pngBytes(1280, 720)], "cover.png", { type: "image/png" });
    vi.stubGlobal(
      "createImageBitmap",
      vi.fn(() => Promise.reject(new Error("Could not decode image."))),
    );
    class UndecodableImage {
      onerror: ((event: Event) => void) | null = null;
      onload: (() => void) | null = null;
      // eslint-disable-next-line @typescript-eslint/no-unused-vars
      set src(url: string) {
        // Every src fails, however it is set, the way an undecodable file does.
        if (url) setTimeout(() => this.onerror?.(new Event("error")), 0);
      }
    }
    vi.stubGlobal("Image", UndecodableImage);

    const result = await prepareImageForUpload(file, { maxBytes: 50 * 1024 * 1024 });

    expect(result).toBe(file);
  });

  it("still resizes a PNG over the max dimension, reading the size from the header", async () => {
    const file = new File([pngBytes(8000, 6000)], "huge.png", { type: "image/png" });
    const close = vi.fn();
    vi.stubGlobal(
      "createImageBitmap",
      vi.fn(() => Promise.resolve({ width: 8000, height: 6000, close })),
    );
    const toBlob = vi.fn((cb: BlobCallback) => {
      cb(new Blob([new Uint8Array(1200)], { type: "image/png" }));
    });
    vi.spyOn(HTMLCanvasElement.prototype, "toBlob").mockImplementation(toBlob);
    vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockReturnValue(
      // eslint-disable-next-line @typescript-eslint/consistent-type-assertions
      { drawImage: vi.fn() } as unknown as CanvasRenderingContext2D,
    );

    const result = await prepareImageForUpload(file, { maxBytes: 5 * 1024 * 1024, maxDimension: 4096 });

    expect(result).not.toBe(file);
    expect(result.type).toBe("image/png");
    expect(toBlob).toHaveBeenCalled();
    expect(close).toHaveBeenCalled();
  });

  it("converts HEIC to JPEG and resizes when the source is too large", async () => {
    vi.stubGlobal("navigator", {
      userAgent:
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
    });
    const file = new File(["heic-bytes"], "photo.heic", { type: "" });
    const close = vi.fn();
    vi.stubGlobal(
      "createImageBitmap",
      vi.fn(() => Promise.resolve({ width: 8000, height: 6000, close })),
    );
    const toBlob = vi.fn((cb: BlobCallback) => {
      cb(new Blob([new Uint8Array(1200)], { type: "image/jpeg" }));
    });
    vi.spyOn(HTMLCanvasElement.prototype, "toBlob").mockImplementation(toBlob);
    // happy-dom's canvas.getContext("2d") is null; this helper only calls drawImage.
    vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockReturnValue(
      // eslint-disable-next-line @typescript-eslint/consistent-type-assertions
      { drawImage: vi.fn() } as unknown as CanvasRenderingContext2D,
    );

    const result = await prepareImageForUpload(file, { maxBytes: 5 * 1024 * 1024, maxDimension: 4096 });

    expect(result).not.toBe(file);
    expect(result.name).toBe("photo.jpg");
    expect(result.type).toBe("image/jpeg");
    expect(toBlob).toHaveBeenCalled();
    expect(close).toHaveBeenCalled();
  });

  it("re-encodes an oversized PNG as PNG so transparency is kept", async () => {
    const file = new File(["png-bytes"], "logo.png", { type: "image/png" });
    const close = vi.fn();
    vi.stubGlobal(
      "createImageBitmap",
      vi.fn(() => Promise.resolve({ width: 8000, height: 6000, close })),
    );
    const toBlob = vi.fn((cb: BlobCallback, type?: string) => {
      cb(new Blob([new Uint8Array(1200)], { type: type ?? "image/png" }));
    });
    vi.spyOn(HTMLCanvasElement.prototype, "toBlob").mockImplementation(toBlob);
    vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockReturnValue(
      // eslint-disable-next-line @typescript-eslint/consistent-type-assertions
      { drawImage: vi.fn() } as unknown as CanvasRenderingContext2D,
    );

    const result = await prepareImageForUpload(file, { maxBytes: 5 * 1024 * 1024, maxDimension: 4096 });

    expect(result).not.toBe(file);
    expect(result.name).toBe("logo.png");
    expect(result.type).toBe("image/png");
    expect(toBlob).toHaveBeenCalledWith(expect.any(Function), "image/png", 1);
    expect(close).toHaveBeenCalled();
  });

  it("leaves a GIF alone so animation is not collapsed", async () => {
    const file = new File(["gif-bytes"], "loop.gif", { type: "image/gif" });
    const result = await prepareImageForUpload(file, { maxBytes: 1 });
    expect(result).toBe(file);
  });

  it("throws when re-encoding cannot get under maxBytes", async () => {
    const file = new File([new Uint8Array(500)], "huge.jpg", { type: "image/jpeg" });
    const close = vi.fn();
    vi.stubGlobal(
      "createImageBitmap",
      vi.fn(() => Promise.resolve({ width: 800, height: 600, close })),
    );
    vi.spyOn(HTMLCanvasElement.prototype, "toBlob").mockImplementation((cb: BlobCallback) => {
      cb(new Blob([new Uint8Array(5000)], { type: "image/jpeg" }));
    });
    vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockReturnValue(
      // eslint-disable-next-line @typescript-eslint/consistent-type-assertions
      { drawImage: vi.fn() } as unknown as CanvasRenderingContext2D,
    );

    await expect(prepareImageForUpload(file, { maxBytes: 100 })).rejects.toThrow("Could not encode image.");
    expect(close).toHaveBeenCalled();
  });
});

describe("installFileDropNavigationGuard", () => {
  const fileDrop = () => {
    const event = new DragEvent("drop", { bubbles: true, cancelable: true });
    Object.defineProperty(event, "dataTransfer", { value: { types: ["Files"], files: [] } });
    return event;
  };

  it("prevents the browser from navigating when a file is dropped on the page", () => {
    const doc = document;
    const uninstall = installFileDropNavigationGuard(doc);
    const event = fileDrop();

    doc.dispatchEvent(event);

    expect(event.defaultPrevented).toBe(true);
    uninstall();
  });

  it("does not cancel a drop on a native file input", () => {
    const doc = document;
    const input = doc.createElement("input");
    input.type = "file";
    doc.body.append(input);
    const uninstall = installFileDropNavigationGuard(doc);
    const event = fileDrop();

    input.dispatchEvent(event);

    expect(event.defaultPrevented).toBe(false);
    uninstall();
    input.remove();
  });
});
