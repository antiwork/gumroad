import { router } from "@inertiajs/react";
import * as React from "react";

import { cast } from "$app/utils/cast";
import FileUtils from "$app/utils/file";
import { getMimeType } from "$app/utils/mimetypes";
import { claimPopstate } from "$app/utils/popstateClaims";
import { assertResponseError, request } from "$app/utils/request";

import {
  type FileUpload,
  removeBundleFile,
  type RetainedFile,
  RetainedFilesEditor,
} from "$app/components/BundleEdit/RetainedFilesEditor";
import { Button, NavigationButton } from "$app/components/Button";
import { showAlert } from "$app/components/server-components/Alert";
import { Alert } from "$app/components/ui/Alert";
import { useConfigureEvaporate } from "$app/components/useConfigureEvaporate";
import { useRefToLatest } from "$app/components/useRefToLatest";

export type FileUploadConfig = { aws_access_key_id: string; s3_url: string; user_id: string };

// The input stays with its files until they are in the bundle, because the browser can drop a picked file along with
// the input it came from (see snapshotPickedFile). `unconfirmedUrl` is set when the server may have added the file but
// its answer never arrived.
type PickedFile = FileUpload & { input: HTMLInputElement; unconfirmedUrl?: string | undefined };

// eslint-disable-next-line no-alert
const confirmLeaving = () => window.confirm("Some files aren't in the bundle yet. Leave this page and lose them?");

const WAITING: FileUpload["status"] = { type: "uploading", progress: null };

const EmailBuyersPrompt = ({
  filesCount,
  emailUrl,
  onClose,
}: {
  filesCount: number;
  emailUrl: string;
  onClose: () => void;
}) => (
  <Alert role="none" variant="info">
    <div className="grid gap-4">
      {filesCount === 1
        ? "File added. Would you like to email your customers about it?"
        : "Files added. Would you like to email your customers about them?"}
      <div className="flex flex-wrap gap-2">
        <Button color="primary" outline onClick={onClose}>
          Skip for now
        </Button>
        <NavigationButton
          color="primary"
          href={emailUrl}
          target="_blank"
          rel="noreferrer"
          // The browser follows the link after this handler, so the link has to outlive it.
          onClick={() => setTimeout(onClose, 100)}
        >
          Write email
        </NavigationButton>
      </div>
    </div>
  </Alert>
);

// Uploads the files a seller adds to a bundle, and adds each one as soon as it is stored: the form's Save isn't
// involved, so a file that took hours to upload can't be lost by not saving.
export const BundleFilesEditor = ({
  bundleId,
  files,
  uploadConfig,
  emailBuyersUrl,
  onAdded,
  onRemoved,
  onUnsavedChange,
}: {
  bundleId: string;
  files: RetainedFile[];
  uploadConfig: FileUploadConfig;
  // Null when there is nobody to email.
  emailBuyersUrl: string | null;
  onAdded: (file: RetainedFile) => void;
  onRemoved: (id: string) => void;
  onUnsavedChange: (hasUnsavedFiles: boolean) => void;
}) => {
  const { evaporateUploader, s3UploadConfig } = useConfigureEvaporate(uploadConfig);
  const [uploads, setUploads] = React.useState<PickedFile[]>([]);
  const uploadsRef = useRefToLatest(uploads);
  // Added since the page opened or the seller last answered the question about emailing buyers.
  const [newFileIds, setNewFileIds] = React.useState<string[]>([]);

  const setStatus = (id: string, status: FileUpload["status"], unconfirmedUrl?: string) =>
    setUploads((current) =>
      current.map((upload) => (upload.id === id ? { ...upload, status, unconfirmedUrl } : upload)),
    );
  const dropUpload = (id: string) => setUploads((current) => current.filter((upload) => upload.id !== id));

  const addToBundle = async (id: string, file: File, url: string) => {
    if (!uploadsRef.current.some((upload) => upload.id === id)) return;
    setStatus(id, { type: "saving" });

    // Adding the same URL again is safe: the server returns the file it already has.
    const failed: FileUpload["status"] = {
      type: "failed",
      message: "Uploaded, but we couldn't confirm it was added",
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
        const { id: fileId } = json.file;
        onAdded(json.file);
        setNewFileIds((current) => [...current.filter((id) => id !== fileId), fileId]);
        dropUpload(id);
      } else if (response.status === 422 && json.error_message) {
        setStatus(id, { type: "failed", message: json.error_message, retry: null });
      } else {
        setStatus(id, failed, url);
      }
    } catch (e) {
      assertResponseError(e);
      setStatus(id, failed, url);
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

  const handleDiscard = async (id: string) => {
    evaporateUploader.cancelUpload(id);
    const upload = uploads.find((upload) => upload.id === id);
    if (upload?.unconfirmedUrl) {
      setStatus(id, { type: "removing" });
      const isGone = await removeBundleFile(bundleId, { url: upload.unconfirmedUrl });
      if (!isGone) return setStatus(id, upload.status, upload.unconfirmedUrl);
    }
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
      if (!confirmLeaving()) event.preventDefault();
    });

    return () => {
      window.removeEventListener("beforeunload", beforeUnload);
      removeInertiaListener();
    };
  }, [hasUnsavedFiles]);

  // Back and Forward start no visit, so Inertia fires no `before` for them. When this hears of one, the browser has
  // moved already, so staying means moving back by as many entries.
  const hasUnsavedFilesRef = useRefToLatest(hasUnsavedFiles);
  React.useEffect(() => {
    const navigation = "navigation" in window ? window.navigation : null;
    // Without the Navigation API, take each move for one step back, the usual case.
    let entriesToReturn = 1;
    const recordMove = ({ from }: NavigationCurrentEntryChangeEvent) => {
      entriesToReturn = from.index - (navigation?.currentEntry?.index ?? 0);
    };
    navigation?.addEventListener("currententrychange", recordMove);

    let isReturning = false;
    const releaseClaim = claimPopstate(() => {
      if (isReturning) {
        isReturning = false;
        return true;
      }
      if (!hasUnsavedFilesRef.current || confirmLeaving()) return false;
      isReturning = true;
      window.history.go(entriesToReturn);
      return true;
    });
    return () => {
      navigation?.removeEventListener("currententrychange", recordMove);
      releaseClaim();
    };
  }, []);

  const newFilesCount = files.filter(({ id }) => newFileIds.includes(id)).length;
  // One question for the whole pick, so it waits for the last file. A failed one can stay listed for good.
  const isAdding = uploads.some(({ status }) => status.type === "uploading" || status.type === "saving");

  return (
    <RetainedFilesEditor
      bundleId={bundleId}
      files={files}
      onRemoved={onRemoved}
      uploads={{
        items: uploads,
        onPick: handlePick,
        onDiscard: (id) => void handleDiscard(id),
        notice: (
          // Mounted before any upload, so the question lands in an existing live region and is announced.
          <div role="status" className="contents">
            {emailBuyersUrl !== null && newFilesCount > 0 && !isAdding ? (
              <EmailBuyersPrompt
                filesCount={newFilesCount}
                emailUrl={emailBuyersUrl}
                onClose={() => setNewFileIds([])}
              />
            ) : null}
          </div>
        ),
      }}
    />
  );
};
