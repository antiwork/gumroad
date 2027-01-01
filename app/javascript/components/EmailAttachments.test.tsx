// @vitest-environment happy-dom
import { cleanup, render, renderHook, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, expect, it, vi } from "vitest";

import {
  EmailAttachments,
  FileAction,
  FileItem,
  FilesDispatchProvider,
  FilesProvider,
  mapEmailFilesToFileState,
  useUploadFiles,
  useUploadSubtitles,
} from "$app/components/EmailAttachments";

const alerts = vi.hoisted((): { message: string; level: string }[] => []);
vi.mock("$app/components/server-components/Alert", () => ({
  showAlert: (message: string, level: string) => alerts.push({ message, level }),
}));

const cancelUpload = vi.hoisted(() => vi.fn());
const scheduledUploads = vi.hoisted((): { onComplete: () => void; onError?: () => void }[] => []);

vi.mock("$app/components/EvaporateUploader", () => ({
  useEvaporateUploader: () => ({
    scheduleUpload: (options: { onComplete: () => void; onError?: () => void }) => {
      scheduledUploads.push(options);
      return 0;
    },
    cancelUpload,
  }),
}));

vi.mock("$app/components/S3UploadConfig", () => ({
  useS3UploadConfig: () => ({
    generateS3KeyForUpload: (guid: string, name: string) => ({
      s3key: `key-${guid}`,
      fileUrl: `https://s3.example/${guid}/${name}`,
    }),
  }),
}));

afterEach(() => {
  cleanup();
  scheduledUploads.length = 0;
  cancelUpload.mockReset();
  alerts.length = 0;
});

it("settles the subtitle upload promise when Evaporate errors", async () => {
  const dispatched: FileAction[] = [];
  const { result } = renderHook(() => useUploadSubtitles(), {
    wrapper: ({ children }: { children: React.ReactNode }) => (
      <FilesDispatchProvider value={(action) => dispatched.push(action)}>{children}</FilesDispatchProvider>
    ),
  });
  if (!result.current) throw new Error("uploader hook returned null");

  const pending = result.current.upload("file-1", [new File(["x"], "huge.srt", { type: "text/plain" })]);
  let settled = false;
  void pending.then(() => {
    settled = true;
  });
  await Promise.resolve();
  expect(settled).toBe(false);
  expect(scheduledUploads).toHaveLength(1);
  expect(dispatched.some((action) => action.type === "start-subtitle-upload")).toBe(true);

  scheduledUploads[0]?.onError?.();
  await pending;
  expect(settled).toBe(true);
  expect(alerts).toEqual([{ message: "Subtitle upload failed.", level: "error" }]);
  expect(cancelUpload).toHaveBeenCalled();
  const removed = dispatched.find((action) => action.type === "remove-subtitle");
  expect(removed).toMatchObject({ type: "remove-subtitle", fileId: "file-1" });
  if (removed?.type === "remove-subtitle") {
    expect(typeof removed.subtitleUrl).toBe("string");
  }
});

it("drops an attachment row and alerts when its upload fails", () => {
  const dispatched: FileAction[] = [];
  const { result } = renderHook(() => useUploadFiles(), {
    wrapper: ({ children }: { children: React.ReactNode }) => (
      <FilesDispatchProvider value={(action) => dispatched.push(action)}>{children}</FilesDispatchProvider>
    ),
  });
  if (!result.current) throw new Error("uploader hook returned null");

  result.current("email-1", [new File(["x"], "huge.zip", { type: "application/zip" })]);
  const started = dispatched.find((action) => action.type === "start-file-upload");
  if (started?.type !== "start-file-upload") throw new Error("upload did not start");

  scheduledUploads[0]?.onError?.();
  expect(alerts).toEqual([{ message: "Could not upload huge.zip. Please try again.", level: "error" }]);
  expect(dispatched).toContainEqual({ type: "remove-file", fileId: started.file.id });
});

it("lists a saved attachment under its display name", () => {
  const savedFile: FileItem = {
    id: "file-1",
    display_name: "Album notes",
    description: null,
    extension: "PDF",
    file_size: 1024,
    is_pdf: true,
    pdf_stamp_enabled: false,
    is_streamable: false,
    stream_only: false,
    is_transcoding_in_progress: false,
    url: "https://s3.example/file-1/original/album-notes-final.pdf",
    subtitle_files: [],
    thumbnail: null,
  };
  render(
    <FilesDispatchProvider value={() => undefined}>
      <FilesProvider value={mapEmailFilesToFileState([savedFile], "email-1")}>
        <EmailAttachments emailId="email-1" isStreamOnly={false} setIsStreamOnly={() => undefined} />
      </FilesProvider>
    </FilesDispatchProvider>,
  );

  expect(screen.getByText("Album notes")).toBeTruthy();
});

it("names a new attachment after the chosen file, without the extension", () => {
  const dispatched: FileAction[] = [];
  const { result } = renderHook(() => useUploadFiles(), {
    wrapper: ({ children }: { children: React.ReactNode }) => (
      <FilesDispatchProvider value={(action) => dispatched.push(action)}>{children}</FilesDispatchProvider>
    ),
  });
  if (!result.current) throw new Error("uploader hook returned null");

  result.current("email-1", [new File(["x"], "Album notes.pdf", { type: "application/pdf" })]);

  const started = dispatched.find((action) => action.type === "start-file-upload");
  if (started?.type !== "start-file-upload") throw new Error("upload did not start");
  expect(started.file).toMatchObject({ display_name: "Album notes", extension: "PDF" });
});
