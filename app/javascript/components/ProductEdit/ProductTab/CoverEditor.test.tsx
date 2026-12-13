// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { AssetPreview } from "$app/parsers/product";

import { CoverEditor } from "$app/components/ProductEdit/ProductTab/CoverEditor";

// The real ReactSortable installs SortableJS on the DOM node, which needs layout happy-dom
// does not provide. Stub it to a plain wrapper that records the options it was handed: the
// bug here is entirely about which options reach SortableJS, so those options ARE the
// contract worth pinning.
type StubbedSortableProps = {
  children?: React.ReactNode;
  tag?: React.ElementType;
  list?: unknown;
  setList?: unknown;
  filter?: string;
  preventOnFilter?: boolean;
};
const sortableProps = vi.hoisted(() => {
  const box: { current: StubbedSortableProps | null } = { current: null };
  return box;
});
vi.mock("react-sortablejs", () => ({
  ReactSortable: ({ children, tag, list: _list, setList: _setList, ...options }: StubbedSortableProps) => {
    sortableProps.current = options;
    const Wrapper = tag ?? "div";
    return <Wrapper>{children}</Wrapper>;
  },
}));

// The remove button is hover-gated on desktop and always shown below `lg`. Report a small
// viewport so it renders unconditionally, which is the touch case this fix is about.
vi.mock("$app/components/useIsAboveBreakpoint", () => ({ useIsAboveBreakpoint: () => false }));

// Radix's popover pulls in its own React copy under vitest's resolution and dies on
// `useMemo`. It is the "add cover" menu, unrelated to the drag surface under test, so stub
// it to plain wrappers rather than fighting the module graph.
vi.mock("$app/components/Popover", () => {
  const Passthrough = ({ children }: { children?: React.ReactNode }) => <div>{children}</div>;
  return {
    Popover: Passthrough,
    PopoverAnchor: Passthrough,
    PopoverContent: Passthrough,
    PopoverTrigger: Passthrough,
  };
});

const uploadFileWithRetry = vi.hoisted(() => vi.fn());
vi.mock("$app/utils/directUpload", async (importOriginal) => ({
  ...(await importOriginal<typeof import("$app/utils/directUpload")>()),
  uploadFileWithRetry,
}));

const showAlert = vi.hoisted(() => vi.fn());
vi.mock("$app/components/server-components/Alert", () => ({ showAlert }));

// Record what DirectUpload is handed and whether the input was already reset.
const uploadCalls = vi.hoisted(() => {
  const calls: { file: File; inputValueAtUpload: string }[] = [];
  return calls;
});
const pickerState = vi.hoisted(() => ({ value: "" }));
vi.mock("$app/data/covers", () => ({
  createCover: () => Promise.resolve([]),
  deleteCover: () => Promise.resolve([]),
}));
vi.mock("$app/utils/prepareImageForUpload", () => ({
  isLikelyImageFile: (file: File) => file.type.startsWith("image/"),
  prepareImageForUpload: (file: File) => Promise.resolve(file),
  heicDecodingLikely: () => false,
}));

afterEach(() => {
  cleanup();
  uploadFileWithRetry.mockReset();
  showAlert.mockReset();
  sortableProps.current = null;
  uploadCalls.length = 0;
});

const cover = (overrides: Partial<AssetPreview> = {}): AssetPreview => ({
  type: "image",
  filetype: "png",
  id: "cover-1",
  url: "https://example.test/cover.png",
  original_url: "https://example.test/cover-original.png",
  thumbnail: null,
  width: 1280,
  height: 720,
  native_width: 1280,
  native_height: 720,
  ...overrides,
});

const renderEditor = (covers: AssetPreview[]) =>
  render(<CoverEditor covers={covers} setCovers={() => {}} permalink="abc" />);

describe("CoverEditor cover removal on touch devices", () => {
  // Four separate support tickets and four manual prod-console soft-deletes came from this:
  // the whole cover tab is a drag surface, so SortableJS claimed the `touchstart` on the
  // remove button and the tap never became a click.
  // See https://github.com/antiwork/gumroad-private/issues/1524
  it("excludes the remove button from the drag surface", () => {
    renderEditor([cover()]);

    expect(sortableProps.current?.filter).toBe("[data-remove-cover]");
  });

  // The half that actually makes the tap work. SortableJS's `preventOnFilter` defaults to
  // true and calls `preventDefault()` on the filtered `touchstart` (sortable.esm.js: the
  // `preventOnFilter && evt.cancelable && evt.preventDefault()` on the filter path), which
  // cancels the synthetic click the browser would otherwise emit. `filter` alone stops the
  // tap being read as a drag but still leaves the button dead on touch.
  it("lets the filtered touch through so it still becomes a click", () => {
    renderEditor([cover()]);

    expect(sortableProps.current?.preventOnFilter).toBe(false);
  });

  // The cap a 3D-model seller hit: 8 covers was too few to show every angle of a listing.
  // The editor's own constant has to move with `Link::MAX_PREVIEW_COUNT`, or the button
  // goes dead before the server would refuse the cover (or lets the seller upload past it).
  it("allows a fifteenth cover and stops the add button at fifteen", () => {
    const covers = (n: number) => Array.from({ length: n }, (_, i) => cover({ id: `cover-${i + 1}` }));

    // The popover is stubbed, so the reachable half of `canAddPreview` in this test is the
    // tooltip: it is set exactly when the cap is reached.
    const { unmount } = renderEditor(covers(14));
    expect(screen.queryByText("Maximum number of previews uploaded")).toBeNull();
    unmount();

    renderEditor(covers(15));
    expect(screen.getByText("Maximum number of previews uploaded")).not.toBeNull();
  });

  // The filter selector has to actually match the button, or both options above are inert.
  it("marks the remove button with the attribute the filter selects on", () => {
    renderEditor([cover()]);

    const button = screen.getByLabelText("Remove cover");
    const filter = String(sortableProps.current?.filter);

    expect(button.matches(filter)).toBe(true);
  });
});

describe("CoverEditor video upload", () => {
  const pickFile = (file: File) => {
    fireEvent.click(screen.getByRole("button", { name: /Upload images or videos/u }));
    const input = screen.getByText("Computer files").closest("label")?.querySelector("input[type=file]");
    if (!(input instanceof HTMLInputElement)) throw new Error("file input not found");
    fireEvent.change(input, { target: { files: [file] } });
  };

  const videoOfSize = (bytes: number) => {
    const file = new File(["x"], "recital.mp4", { type: "video/mp4" });
    Object.defineProperty(file, "size", { value: bytes });
    return file;
  };

  it("refuses a video over the cover limit before any upload starts", async () => {
    renderEditor([]);
    pickFile(videoOfSize(10 * 1024 * 1024 * 1024));

    await waitFor(() =>
      expect(showAlert).toHaveBeenCalledWith(
        "Cover videos must be smaller than 500 MB. To share a larger video, add it in the Content tab.",
        "error",
      ),
    );
    expect(uploadFileWithRetry).not.toHaveBeenCalled();
  });

  it("shows the percent sent while a video cover uploads", async () => {
    let reportProgress: ((fraction: number) => void) | undefined;
    uploadFileWithRetry.mockImplementation(
      (_file: File, _url: string, _attempts: unknown, onProgress: (fraction: number) => void) => {
        reportProgress = onProgress;
        return new Promise(() => {});
      },
    );
    renderEditor([]);
    pickFile(videoOfSize(20 * 1024 * 1024));

    await waitFor(() => expect(uploadFileWithRetry).toHaveBeenCalled());
    expect(screen.getByText("Preparing upload…")).toBeTruthy();
    act(() => reportProgress?.(0.42));
    expect(screen.getByText("42%")).toBeTruthy();
    expect(screen.getByLabelText("Upload progress")).toBeTruthy();
    act(() => reportProgress?.(1));
    expect(screen.getByText("Saving cover…")).toBeTruthy();
  });
});

describe("CoverEditor file uploads", () => {
  // Resetting <input type="file"> revokes the picked File in Chromium. On Android the
  // checksum read inside DirectUpload then failed with "Error reading <name>" and the
  // seller never got a cover (gp#5925). Upload a copy, and keep the input until it settles.
  it("uploads a copy of the picked file and resets the input only after the upload", async () => {
    uploadFileWithRetry.mockImplementation((file: File) => {
      uploadCalls.push({ file, inputValueAtUpload: pickerState.value });
      return Promise.resolve({ signed_id: "signed-blob" });
    });
    renderEditor([]);
    fireEvent.click(screen.getByText("Upload images or videos"));

    const input = document.querySelector('input[type="file"]');
    if (!(input instanceof HTMLInputElement)) throw new Error("Expected a file input");
    pickerState.value = "C:\\fakepath\\cover.jpg";
    Object.defineProperty(input, "value", {
      configurable: true,
      get: () => pickerState.value,
      set: (value: string) => {
        pickerState.value = value;
      },
    });
    const picked = new File(["jpeg bytes"], "cover.jpg", { type: "image/jpeg" });
    Object.defineProperty(input, "files", { configurable: true, value: [picked] });
    fireEvent.change(input);

    await waitFor(() => expect(uploadCalls).toHaveLength(1));
    const [call] = uploadCalls;
    expect(call?.file).not.toBe(picked);
    expect(call?.file.name).toBe("cover.jpg");
    expect(await call?.file.text()).toBe("jpeg bytes");
    expect(call?.inputValueAtUpload).toBe("C:\\fakepath\\cover.jpg");
    await waitFor(() => expect(pickerState.value).toBe(""));
  });
});
