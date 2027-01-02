// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import { Editor } from "@tiptap/core";
import { EditorContent } from "@tiptap/react";
import StarterKit from "@tiptap/starter-kit";
import * as React from "react";
import { afterEach, describe, expect, it } from "vitest";

import { LicenseKey, LicenseProvider } from "$app/components/TiptapExtensions/LicenseKey";

let editor: Editor;
afterEach(() => {
  cleanup();
  editor.destroy();
});

const toggle = "Limit how many devices can use each license key";

const renderBlock = async (
  initialLimit: number | null | undefined,
  { isMultiSeatLicense = false, deviceLimitHelpAvailable = false } = {},
) => {
  const saved = { current: initialLimit };
  editor = new Editor({
    extensions: [StarterKit, LicenseKey],
    content: { type: "doc", content: [{ type: "licenseKey" }] },
  });
  const Harness = () => {
    const [deviceLimit, setDeviceLimit] = React.useState(initialLimit);
    saved.current = deviceLimit;
    return (
      <LicenseProvider
        value={{
          licenseKey: "SAMPLE-KEY",
          isMultiSeatLicense,
          seats: null,
          onIsMultiSeatLicenseChange: () => undefined,
          deviceLimit,
          deviceLimitHelpAvailable,
          onDeviceLimitChange: setDeviceLimit,
        }}
      >
        <EditorContent editor={editor} />
      </LicenseProvider>
    );
  };
  render(<Harness />);
  await act(() => Promise.resolve());
  return saved;
};

describe("License key device limit setting", () => {
  it("sets a limit, and clears it when the seller turns the setting off", async () => {
    const saved = await renderBlock(null);
    expect(screen.queryByLabelText("Devices per license key")).toBeNull();

    fireEvent.click(screen.getByLabelText(toggle));
    fireEvent.change(screen.getByLabelText("Devices per license key"), { target: { value: "3" } });
    expect(saved.current).toBe(3);
    screen.getByText(/each copy adds this many devices/u);

    fireEvent.click(screen.getByLabelText(toggle));
    expect(saved.current).toBeNull();
    expect(screen.queryByLabelText("Devices per license key")).toBeNull();
  });

  it("hides the help link during a seller-only rollout", async () => {
    await renderBlock(2);
    expect(screen.queryByRole("link", { name: "Learn more" })).toBeNull();
  });

  it("links to the help section once it is public", async () => {
    await renderBlock(2, { deviceLimitHelpAvailable: true });
    expect(screen.getByRole("link", { name: "Learn more" }).getAttribute("href")).toContain("#device-limit");
  });

  it("keeps the setting on while the seller types a new number", async () => {
    const saved = await renderBlock(2);

    fireEvent.change(screen.getByLabelText("Devices per license key"), { target: { value: "" } });

    expect(saved.current).toBeNull();
    expect(screen.getByLabelText<HTMLInputElement>("Devices per license key").value).toBe("");
  });

  it("counts devices for each seat when customers choose their seats", async () => {
    await renderBlock(2, { isMultiSeatLicense: true });

    expect(screen.getByLabelText<HTMLInputElement>("Devices per seat").value).toBe("2");
    expect(screen.queryByText(/each copy adds this many devices/u)).toBeNull();
  });

  it("is not offered when the seller can't limit devices", async () => {
    await renderBlock(undefined);

    expect(screen.queryByLabelText(toggle)).toBeNull();
  });
});
