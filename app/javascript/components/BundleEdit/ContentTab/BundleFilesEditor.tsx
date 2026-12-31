import { router } from "@inertiajs/react";
import * as React from "react";

import { cast } from "$app/utils/cast";
import FileUtils from "$app/utils/file";
import { getMimeType } from "$app/utils/mimetypes";
import { assertResponseError, request } from "$app/utils/request";

import {
  type FileUpload,
  type RetainedFile,
  RetainedFilesEditor,
} from "$app/components/BundleEdit/RetainedFilesEditor";
import { showAlert } from "$app/components/server-components/Alert";
import { useConfigureEvaporate } from "$app/components/useConfigureEvaporate";
import { useRefToLatest } from "$app/components/useRefToLatest";

export type FileUploadConfig = { aws_access_key_id: string; s3_url: string; user_id: string };

// The input stays with its files until they are in the bundle, because the browser can drop a picked file along with
// the input it came from (see snapshotPickedFile).
type PickedFile = FileUpload & { input: HTMLInputElement };

const WAITING: FileUpload["status"] = { type: "uploading", progress: null };

// Uploads the files a seller adds to a bundle, and adds each one as soon as it is stored: the form's Save isn't
// involved, so a file that took hours to upload can't be lost by not saving.
export const BundleFilesEditor = ({
  bundleId,
  files,
  uploadConfig,
  onAdded,
  onRemoved,
  onUnsavedChange,
}: {
  bundleId: string;
  files: RetainedFile[];
  uploadConfig: FileUploadConfig;
  onAdded: (file: RetainedFile) => void;
  onRemoved: (id: string) => void;
  onUnsavedChange: (hasUnsavedFiles: boolean) => void;
}) => {
  const { evaporateUploader, s3UploadConfig } = useConfigureEvaporate(uploadConfig);
  const [uploads, setUploads] = React.useState<PickedFile[]>([]);
  const uploadsRef = useRefToLatest(uploads);

  const setStatus = (id: string, status: FileUpload["status"]) =>
    setUploads((current) => current.map((upload) => (upload.id === id ? { ...upload, status } : upload)));
  const dropUpload = (id: string) => setUploads((current) => current.filter((upload) => upload.id !== id));

  const addToBundle = async (id: string, file: File, url: string) => {
    if (!uploadsRef.current.some((upload) => upload.id === id)) return;
    setStatus(id, { type: "saving" });

    // Adding the same URL again is safe: the server returns the file it already has.
    const failed: FileUpload["status"] = {
      type: "failed",
      message: "Uploaded, but we couldn't add it to the bundle",
      retry: () => void addToBundle(id, file, url),
    };
    try {
      const response = await request({
        method: "POST",
        accept: "json",
        url: Routes.add_file_bundle_product_path(bundleId),
        data: { url, name: FileUtils.getFileNameWithoutExtension(file.name), size: file.size },
      });
      const json = cast<{ file?: RetainedFile; error_message?: string }>(await response.json().catch(() => ({})));
      if (response.ok && json.file) {
        onAdded(json.file);
        dropUpload(id);
      } else if (response.status === 422 && json.error_message) {
        setStatus(id, { type: "failed", message: json.error_message, retry: null });
      } else {
        setStatus(id, failed);
      }
    } catch (e) {
      assertResponseError(e);
      setStatus(id, failed);
    }
  };

  const startUpload = (id: string, file: File) => {
    const { s3key, fileUrl } = s3UploadConfig.generateS3KeyForUpload(FileUtils.generateGuid(), file.name);
    return evaporateUploader.scheduleUpload({
      cancellationKey: id,
      name: s3key,
      file,
      mimeType: getMimeType(file.name),
      onProgress: (progress) => setStatus(id, { type: "uploading", progress }),
      onComplete: () => void addToBundle(id, file, fileUrl),
      onError: () =>
        setStatus(id, {
          type: "failed",
          message: "Upload failed",
          retry: () => {
            setStatus(id, WAITING);
            startUpload(id, file);
          },
        }),
    });
  };

  const handlePick = (input: HTMLInputElement) => {
    const picked = [...(input.files ?? [])].flatMap((file): PickedFile[] => {
      const id = FileUtils.generateGuid();
      const refusal = startUpload(id, file);
      if (typeof refusal === "string") {
        showAlert(refusal, "error");
        return [];
      }
      return [{ id, file, input, status: WAITING }];
    });
    setUploads((current) => [...current, ...picked]);
  };

  const handleDiscard = (id: string) => {
    evaporateUploader.cancelUpload(id);
    dropUpload(id);
  };

  React.useEffect(() => () => uploadsRef.current.forEach(({ id }) => evaporateUploader.cancelUpload(id)), []);

  const hasUnsavedFiles = uploads.length > 0;
  React.useEffect(() => {
    onUnsavedChange(hasUnsavedFiles);
    if (!hasUnsavedFiles) return;

    const beforeUnload = (evt: BeforeUnloadEvent) => evt.preventDefault();
    window.addEventListener("beforeunload", beforeUnload);

    const removeInertiaListener = router.on("before", (event) => {
      const visit = event.detail.visit;
      if (visit.method !== "get" || visit.prefetch || visit.async || visit.preserveState === true) return;
      // eslint-disable-next-line no-alert
      if (!window.confirm("Some files aren't saved yet. Leave this page and lose them?")) event.preventDefault();
    });

    return () => {
      window.removeEventListener("beforeunload", beforeUnload);
      removeInertiaListener();
    };
  }, [hasUnsavedFiles]);

  return (
    <RetainedFilesEditor
      bundleId={bundleId}
      files={files}
      onRemoved={onRemoved}
      uploads={{ items: uploads, onPick: handlePick, onDiscard: handleDiscard }}
    />
  );
};
