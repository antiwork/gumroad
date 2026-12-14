// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, expect, it, vi } from "vitest";

import { ImageUploader } from "$app/components/ImageUploader";

vi.mock("$app/utils/prepareImageForUpload", () => ({
  isLikelyImageFile: () => true,
  prepareImageForUpload: (file: File) => Promise.resolve(file),
  heicDecodingLikely: () => false,
}));

vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));

const AVATAR = "https://cdn.example.com/avatar.png";

const renderFilled = (onSelectFile: (file: File) => Promise<void>) => {
  const onRemove = vi.fn();
  render(
    <ImageUploader
      helpText="Your image must be at least 200x200px and must be in JPG or PNG format."
      imageUrl={AVATAR}
      allowedExtensions={["jpeg", "jpg", "png"]}
      onSelectFile={onSelectFile}
      onRemove={onRemove}
      imageAlt="Current avatar"
      circular
    />,
  );
  return { onRemove };
};

const selectFile = () => {
  const input = document.querySelector('input[type="file"]');
  if (!(input instanceof HTMLInputElement)) throw new Error("Expected a file input");
  let pickerValue = "fake\\new.png";
  Object.defineProperty(input, "value", {
    configurable: true,
    get: () => pickerValue,
    set: (value: string) => {
      pickerValue = value;
    },
  });
  Object.defineProperty(input, "files", {
    configurable: true,
    value: [new File(["pixels"], "new.png", { type: "image/png" })],
  });
  fireEvent.change(input);
};

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

// A seller with an existing avatar used to see only the picture and a trash button, with no way
// to replace the image, so "how do I upload a new logo?" arrived as a support ticket.
it("offers an Edit menu whose Upload new image item opens the file picker and uploads over the existing image", async () => {
  const onSelectFile = vi.fn().mockResolvedValue(undefined);
  const { onRemove } = renderFilled(onSelectFile);

  expect(screen.getByAltText("Current avatar")).toBeTruthy();
  const input = document.querySelector('input[type="file"]');
  if (!(input instanceof HTMLInputElement)) throw new Error("Expected a file input");
  const openPicker = vi.spyOn(input, "click");

  fireEvent.click(screen.getByRole("button", { name: "Edit" }));
  fireEvent.click(await screen.findByRole("menuitem", { name: "Upload new image" }));
  expect(openPicker).toHaveBeenCalledTimes(1);

  selectFile();

  await waitFor(() => expect(onSelectFile).toHaveBeenCalledTimes(1));
  expect(onSelectFile.mock.calls[0]?.[0]).toBeInstanceOf(File);
  expect(onRemove).not.toHaveBeenCalled();
});

it("keeps Remove in the Edit menu", async () => {
  const { onRemove } = renderFilled(vi.fn().mockResolvedValue(undefined));

  fireEvent.click(screen.getByRole("button", { name: "Edit" }));
  fireEvent.click(await screen.findByRole("menuitem", { name: "Remove" }));

  expect(onRemove).toHaveBeenCalledTimes(1);
});

it("shows the empty-state Upload control when there is no image yet", () => {
  render(
    <ImageUploader
      helpText="Your image must be in JPG or PNG format."
      imageUrl={null}
      allowedExtensions={["jpeg", "jpg", "png"]}
      onSelectFile={vi.fn().mockResolvedValue(undefined)}
      onRemove={vi.fn()}
      imageAlt="Current avatar"
    />,
  );

  expect(screen.getByText("Upload")).toBeTruthy();
  expect(screen.queryByRole("button", { name: "Edit" })).toBeNull();
});

// Resetting <input type="file"> revokes the picked File in Chromium, and on Android the later
// read failed with "Error reading <name>" (gp#5925). Hand on a copy; reset after it is handled.
it("hands on a copy of the picked file and resets the input only after it is handled", async () => {
  let valueDuringSelect: string | null = null;
  const onSelectFile = vi.fn((_file: File) => {
    valueDuringSelect = document.querySelector<HTMLInputElement>('input[type="file"]')?.value ?? null;
    return Promise.resolve();
  });
  renderFilled(onSelectFile);
  const input = document.querySelector('input[type="file"]');

  selectFile();

  await waitFor(() => expect(onSelectFile).toHaveBeenCalledTimes(1));
  const handed = onSelectFile.mock.calls[0]?.[0];
  if (!(input instanceof HTMLInputElement) || !handed) throw new Error("Expected a file input and a file");
  expect(handed).not.toBe(input.files?.[0]);
  expect(await handed.text()).toBe("pixels");
  expect(valueDuringSelect).toBe("fake\\new.png");
  await waitFor(() => expect(input.value).toBe(""));
});
