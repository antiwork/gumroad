// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { assertDefined } from "$app/utils/assert";
import { installPopstateClaims } from "$app/utils/popstateClaims";

import { BundleFilesEditor } from "$app/components/BundleEdit/ContentTab/BundleFilesEditor";
import { type RetainedFile } from "$app/components/BundleEdit/RetainedFilesEditor";
import { showAlert } from "$app/components/server-components/Alert";

type ScheduledUpload = {
  cancellationKey: string;
  name: string;
  file: File;
  onProgress: (progress: { percent: number; bitrate: number }) => void;
  onComplete: () => void;
  onError: () => void;
};
type VisitListener = (event: { detail: { visit: object }; preventDefault: () => void }) => void;

const uploader = vi.hoisted(() => ({
  scheduleUpload: vi.fn<(upload: ScheduledUpload) => number | string>(),
  cancelUpload: vi.fn<(key: string) => void>(),
}));
vi.mock("$app/components/useConfigureEvaporate", () => ({
  useConfigureEvaporate: () => ({
    evaporateUploader: uploader,
    s3UploadConfig: {
      generateS3KeyForUpload: (guid: string, name: string) => ({
        s3key: `attachments/seller/${guid}/original/${name}`,
        fileUrl: `https://storage.example/attachments/seller/${guid}/original/${name}`,
      }),
    },
  }),
}));
const visits = vi.hoisted((): { listeners: Set<VisitListener> } => ({ listeners: new Set() }));
vi.mock("@inertiajs/react", () => ({
  router: {
    on: (_event: string, listener: VisitListener) => {
      visits.listeners.add(listener);
      return () => visits.listeners.delete(listener);
    },
  },
}));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));

const UNCONFIRMED = "Uploaded, but we couldn't confirm it was added";

const jsonResponse = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

const savedFile: RetainedFile = { id: "file-1", name: "Everything", filetype: "zip", size: "9 GB" };
const everything = new File(["zip"], "Everything.zip", { type: "application/zip" });
const notes = new File(["pdf"], "Printing notes.pdf", { type: "application/pdf" });

const onUnsavedChange = vi.fn<(hasUnsavedFiles: boolean) => void>();

// Mirrors the Content tab, which lists the files it is told about.
const Harness = ({ emailBuyersUrl = null }: { emailBuyersUrl?: string | null }) => {
  const [files, setFiles] = React.useState<RetainedFile[]>([]);
  return (
    <BundleFilesEditor
      bundleId="bundle-id"
      files={files}
      uploadConfig={{ aws_access_key_id: "key", s3_url: "https://storage.example", user_id: "seller" }}
      emailBuyersUrl={emailBuyersUrl}
      onAdded={(file) => setFiles((current) => [...current, file])}
      onRemoved={(id) => setFiles((current) => current.filter((file) => file.id !== id))}
      onUnsavedChange={onUnsavedChange}
    />
  );
};

// As in the browser, where these are installed before Inertia listens for Back and Forward.
installPopstateClaims();
const inertiaPopstate = vi.fn<() => void>();
window.addEventListener("popstate", inertiaPopstate);

describe("BundleFilesEditor", () => {
  let fetchMock: ReturnType<typeof vi.fn<typeof fetch>>;

  const fileInput = () => screen.getByLabelText("Upload files", { selector: "input" });
  const pick = (...files: File[]) => fireEvent.change(fileInput(), { target: { files } });
  const upload = (index = 0) => assertDefined(uploader.scheduleUpload.mock.calls[index])[0];
  const complete = (index = 0) => act(() => upload(index).onComplete());
  const rows = () => screen.queryAllByRole("listitem").map((row) => row.textContent);
  const row = (name: string) =>
    assertDefined(screen.getAllByRole("listitem").find((item) => within(item).queryByText(name)));

  // Whether the page lets a visit happen. The listener asks the seller, who declines here.
  const visitGoesAhead = (visit: object = {}) => {
    let prevented = false;
    visits.listeners.forEach((listener) =>
      listener({ detail: { visit: { method: "get", ...visit } }, preventDefault: () => (prevented = true) }),
    );
    return !prevented;
  };

  beforeEach(() => {
    vi.resetAllMocks();
    visits.listeners.clear();
    vi.stubGlobal("Routes", {
      add_file_bundle_product_path: (id: string) => `/bundles/${id}/product/add_file`,
      remove_file_bundle_product_path: (id: string) => `/bundles/${id}/product/remove_file`,
    });
    fetchMock = vi.fn<typeof fetch>(() => Promise.resolve(jsonResponse({ success: true, file: savedFile })));
    vi.stubGlobal("fetch", fetchMock);
    vi.stubGlobal(
      "confirm",
      vi.fn(() => false),
    );
  });

  afterEach(() => {
    cleanup();
    vi.unstubAllGlobals();
  });

  it("adds a picked file to the bundle as soon as it is stored", async () => {
    render(<Harness />);

    pick(everything);
    expect(rows()).toEqual(["EverythingWaiting to upload...Cancel"]);

    act(() => upload().onProgress({ percent: 0.45, bitrate: 1024 }));
    expect(within(row("Everything")).getByText(/^45% of /u)).toBeDefined();
    expect(fetchMock).not.toHaveBeenCalled();

    complete();
    expect(rows()).toEqual(["EverythingSaving..."]);

    await waitFor(() => expect(rows()).toEqual(["EverythingZIP · 9 GBRemove"]));
    const [url, init] = assertDefined(fetchMock.mock.calls[0]);
    expect(url).toBe("/bundles/bundle-id/product/add_file");
    expect(JSON.parse(String(init?.body))).toEqual({
      url: `https://storage.example/${upload().name}`,
      name: "Everything",
      size: everything.size,
    });
  });

  it("drops a cancelled file and keeps the others", () => {
    render(<Harness />);
    pick(everything, notes);

    fireEvent.click(screen.getByRole("button", { name: "Cancel Everything" }));

    expect(uploader.cancelUpload).toHaveBeenCalledWith(upload(0).cancellationKey);
    expect(rows()).toEqual(["Printing notesWaiting to upload...Cancel"]);

    // The last request of an upload can still answer after the cancel.
    complete(0);
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("uploads again under another key when an upload fails", async () => {
    render(<Harness />);
    pick(everything);
    act(() => upload().onError());
    expect(within(row("Everything")).getByRole("alert").textContent).toBe("Upload failed");

    fireEvent.click(screen.getByRole("button", { name: "Try again: Everything" }));

    expect(rows()).toEqual(["EverythingWaiting to upload...Cancel"]);
    expect(upload(1).name).not.toBe(upload(0).name);
    complete(1);
    await waitFor(() => expect(rows()).toEqual(["EverythingZIP · 9 GBRemove"]));
  });

  const unconfirmedAnswers: [string, () => Promise<Response>][] = [
    ["the server fails", () => Promise.resolve(jsonResponse({}, 500))],
    ["the connection drops", () => Promise.reject(new TypeError("Failed to fetch"))],
    ["the answer isn't the file", () => Promise.resolve(new Response("<html></html>", { status: 200 }))],
  ];

  it.each(unconfirmedAnswers)(
    "adds the stored file again without a second upload when %s",
    async (_reason, respond) => {
      fetchMock.mockImplementationOnce(respond);
      render(<Harness />);
      pick(everything);
      complete();
      await waitFor(() => expect(within(row("Everything")).getByRole("alert").textContent).toBe(UNCONFIRMED));

      fireEvent.click(screen.getByRole("button", { name: "Try again: Everything" }));

      await waitFor(() => expect(rows()).toEqual(["EverythingZIP · 9 GBRemove"]));
      expect(uploader.scheduleUpload).toHaveBeenCalledTimes(1);
      const [first, second] = fetchMock.mock.calls.map(([, init]) => init?.body);
      expect(second).toBe(first);
    },
  );

  it.each(unconfirmedAnswers)("has the server remove a file it may have added when %s", async (_reason, respond) => {
    fetchMock.mockImplementationOnce(respond);
    render(<Harness />);
    pick(everything);
    complete();
    await waitFor(() => expect(within(row("Everything")).getByRole("alert").textContent).toBe(UNCONFIRMED));

    fireEvent.click(screen.getByRole("button", { name: "Remove Everything" }));

    expect(rows()).toEqual(["EverythingRemoving..."]);
    await waitFor(() => expect(rows()).toEqual([]));
    const [url, init] = assertDefined(fetchMock.mock.calls[1]);
    expect(url).toBe("/bundles/bundle-id/product/remove_file");
    expect(JSON.parse(String(init?.body))).toEqual({ url: `https://storage.example/${upload().name}` });
  });

  it("keeps the file listed until the server confirms the removal", async () => {
    fetchMock.mockRejectedValueOnce(new TypeError("Failed to fetch"));
    fetchMock.mockRejectedValueOnce(new TypeError("Failed to fetch"));
    render(<Harness />);
    pick(everything);
    complete();
    await waitFor(() => expect(within(row("Everything")).getByRole("alert").textContent).toBe(UNCONFIRMED));

    fireEvent.click(screen.getByRole("button", { name: "Remove Everything" }));

    await waitFor(() => expect(rows()).toEqual([`Everything${UNCONFIRMED}Try againRemove`]));
    expect(showAlert).toHaveBeenCalledWith(
      "We couldn't confirm the file was removed. Refresh the page to check.",
      "error",
    );

    fireEvent.click(screen.getByRole("button", { name: "Remove Everything" }));
    await waitFor(() => expect(rows()).toEqual([]));
    expect(fetchMock.mock.calls.map(([url]) => url)).toEqual([
      "/bundles/bundle-id/product/add_file",
      "/bundles/bundle-id/product/remove_file",
      "/bundles/bundle-id/product/remove_file",
    ]);
  });

  it("shows why the server refused a file, which trying again wouldn't change", async () => {
    fetchMock.mockResolvedValueOnce(jsonResponse({ success: false, error_message: "Rename it." }, 422));
    render(<Harness />);
    pick(everything);
    complete();

    await waitFor(() => expect(within(row("Everything")).getByRole("alert").textContent).toBe("Rename it."));
    expect(screen.queryByRole("button", { name: "Try again: Everything" })).toBeNull();

    fireEvent.click(screen.getByRole("button", { name: "Remove Everything" }));
    expect(rows()).toEqual([]);
    expect(fetchMock).toHaveBeenCalledTimes(1);
  });

  it("says when a file is too large and takes the others", () => {
    uploader.scheduleUpload.mockReturnValueOnce("File size too large.");
    render(<Harness />);

    pick(everything, notes);

    expect(showAlert).toHaveBeenCalledWith("File size too large.", "error");
    expect(rows()).toEqual(["Printing notesWaiting to upload...Cancel"]);
  });

  it("gives each pick its own input, because resetting one can drop the files it still uploads", () => {
    render(<Harness />);
    const first = fileInput();

    pick(everything);

    expect(fileInput()).not.toBe(first);
    expect(first).toHaveProperty("files", [everything]);
  });

  it("asks before the page is left only while a file isn't in the bundle", async () => {
    render(<Harness />);
    expect(visitGoesAhead()).toBe(true);

    pick(everything);

    expect(onUnsavedChange).toHaveBeenLastCalledWith(true);
    expect(visitGoesAhead()).toBe(false);
    expect(window.dispatchEvent(new Event("beforeunload", { cancelable: true }))).toBe(false);
    // A save, a prefetch and a search in the product picker all stay on the page.
    expect(
      [{ method: "put" }, { prefetch: true }, { async: true }, { preserveState: true }].map(visitGoesAhead),
    ).toEqual([true, true, true, true]);

    complete();
    await waitFor(() => expect(onUnsavedChange).toHaveBeenLastCalledWith(false));
    expect(visitGoesAhead()).toBe(true);
    expect(window.dispatchEvent(new Event("beforeunload", { cancelable: true }))).toBe(true);
  });

  // The browser moves first and tells the page afterwards.
  const move = (navigation: EventTarget & { currentEntry: { index: number } }, to: number) => {
    const from = navigation.currentEntry;
    navigation.currentEntry = { index: to };
    navigation.dispatchEvent(Object.assign(new Event("currententrychange"), { from }));
    window.dispatchEvent(new PopStateEvent("popstate"));
  };

  it.each([
    ["Back", 4],
    ["Forward", 6],
    ["a jump over several entries", 2],
  ])("asks once on %s, and stays when the seller declines", async (_name, target) => {
    const navigation = Object.assign(new EventTarget(), { currentEntry: { index: 5 } });
    vi.stubGlobal("navigation", navigation);
    const go = vi
      .spyOn(window.history, "go")
      .mockImplementation((delta = 0) => move(navigation, navigation.currentEntry.index + delta));
    render(<Harness />);
    pick(everything);

    move(navigation, target);

    expect(window.confirm).toHaveBeenCalledTimes(1);
    expect(go).toHaveBeenCalledTimes(1);
    expect(navigation.currentEntry.index).toBe(5);
    expect(inertiaPopstate).not.toHaveBeenCalled();

    vi.mocked(window.confirm).mockReturnValue(true);
    move(navigation, target);
    expect(navigation.currentEntry.index).toBe(target);
    expect(inertiaPopstate).toHaveBeenCalledTimes(1);

    complete();
    await waitFor(() => expect(onUnsavedChange).toHaveBeenLastCalledWith(false));
    move(navigation, 5);
    expect(window.confirm).toHaveBeenCalledTimes(2);
    expect(inertiaPopstate).toHaveBeenCalledTimes(2);
  });

  describe("the question about emailing buyers", () => {
    const one = "File added. Would you like to email your customers about it?";
    const several = "Files added. Would you like to email your customers about them?";
    const question = () => screen.queryByText(/Would you like to email your customers/u)?.childNodes[0]?.textContent;
    const answerWith = (...files: RetainedFile[]) =>
      files.forEach((file) => fetchMock.mockResolvedValueOnce(jsonResponse({ success: true, file })));
    const notesFile: RetainedFile = { id: "file-2", name: "Printing notes", filetype: "pdf", size: "1 MB" };

    it("comes once for a pick, after its last file, and follows the files that stay", async () => {
      render(<Harness emailBuyersUrl="/emails/new" />);
      expect(question()).toBeUndefined();
      answerWith(savedFile, notesFile);
      pick(everything, notes);

      complete(0);
      await screen.findByRole("button", { name: "Remove Everything" });
      expect(question()).toBeUndefined();

      complete(1);
      await waitFor(() => expect(question()).toBe(several));
      expect(screen.getByRole("link", { name: "Write email" }).getAttribute("href")).toBe("/emails/new");

      for (const [name, rest] of [
        ["Everything", one],
        ["Printing notes", undefined],
      ] as const) {
        fireEvent.click(screen.getByRole("button", { name: `Remove ${name}` }));
        fireEvent.click(within(screen.getByRole("dialog")).getByRole("button", { name: "Remove" }));
        await waitFor(() => expect(question()).toBe(rest));
      }
    });

    it("goes away with an answer and comes back for the next file only", async () => {
      render(<Harness emailBuyersUrl="/emails/new" />);
      answerWith(savedFile, notesFile);
      pick(everything);
      complete(0);
      await waitFor(() => expect(question()).toBe(one));
      fireEvent.click(screen.getByRole("button", { name: "Skip for now" }));
      expect(question()).toBeUndefined();

      pick(notes);
      complete(1);
      await waitFor(() => expect(question()).toBe(one));
      fireEvent.click(screen.getByRole("link", { name: "Write email" }));
      await waitFor(() => expect(question()).toBeUndefined());
    });

    it("comes although another file failed", async () => {
      render(<Harness emailBuyersUrl="/emails/new" />);
      pick(everything, notes);
      act(() => upload(1).onError());
      complete(0);
      await waitFor(() => expect(question()).toBe(one));
    });

    it("doesn't come when there is nobody to email", async () => {
      render(<Harness />);
      pick(everything);
      complete(0);
      await screen.findByRole("button", { name: "Remove Everything" });
      expect(question()).toBeUndefined();
    });
  });

  it("stops the uploads when the seller leaves anyway", () => {
    const { unmount } = render(<Harness />);
    pick(everything, notes);

    unmount();

    expect(uploader.cancelUpload.mock.calls.flat()).toEqual([upload(0).cancellationKey, upload(1).cancellationKey]);
  });
});
