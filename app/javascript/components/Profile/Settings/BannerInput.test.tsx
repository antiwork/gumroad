// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, expect, it, vi } from "vitest";

import { BannerInput } from "$app/components/Profile/Settings/BannerInput";
import { showAlert } from "$app/components/server-components/Alert";

const { create } = vi.hoisted(() => ({ create: vi.fn() }));

vi.mock("@rails/activestorage", () => ({
  DirectUpload: class {
    create = create;
  },
}));
vi.mock("$app/utils/prepareImageForUpload", () => ({
  isLikelyImageFile: () => true,
  prepareImageForUpload: (file: File) => Promise.resolve(file),
  heicDecodingLikely: () => false,
}));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

const upload = () => {
  const onChange = vi.fn();
  render(<BannerInput bannerUrl={null} disabled={false} onChange={onChange} />);
  const input = document.querySelector('input[type="file"]');
  if (!(input instanceof HTMLInputElement)) throw new Error("Expected a file input");
  fireEvent.change(input, { target: { files: [new File(["x"], "banner.png", { type: "image/png" })] } });
  return onChange;
};

it("hands over the uploaded banner", async () => {
  create.mockImplementation((done: (error: null, blob: object) => void) =>
    done(null, { key: "banner-key", signed_id: "signed-banner" }),
  );

  const onChange = upload();

  await waitFor(() => expect(onChange).toHaveBeenCalledWith({ key: "banner-key", signedId: "signed-banner" }));
  expect(showAlert).not.toHaveBeenCalled();
});

it("says in plain words that an upload failed and lets the seller try again", async () => {
  create.mockImplementation((done: (error: string) => void) =>
    done('Error creating Blob for "banner.png". Status: 422'),
  );

  const onChange = upload();

  await waitFor(() => expect(showAlert).toHaveBeenCalledWith("Your banner did not upload. Please try again.", "error"));
  expect(onChange).not.toHaveBeenCalled();
  await waitFor(() => expect(screen.getByText("Upload")).toBeTruthy());
});
