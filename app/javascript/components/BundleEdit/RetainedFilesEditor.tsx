import { Paperclip, X } from "@boxicons/react";
import * as React from "react";

import { cast } from "$app/utils/cast";
import { classNames } from "$app/utils/classNames";
import FileUtils from "$app/utils/file";
import { assertResponseError, RateLimitError, request } from "$app/utils/request";
import { summarizeUploadProgress } from "$app/utils/summarizeUploadProgress";

import { Button } from "$app/components/Button";
import { Modal } from "$app/components/Modal";
import { showAlert } from "$app/components/server-components/Alert";
import { Alert } from "$app/components/ui/Alert";
import { FieldsetDescription } from "$app/components/ui/Fieldset";
import { type UploadProgress } from "$app/components/useConfigureEvaporate";

export type RetainedFile = {
  id: string;
  name: string;
  filetype: string | null;
  size: string | null;
};

// A picked file on its way to the bundle's files.
export type FileUpload = {
  id: string;
  file: File;
  status:
    | { type: "uploading"; progress: UploadProgress | null } // null while it waits for the file before it
    | { type: "saving" }
    | { type: "removing" }
    | { type: "failed"; message: string; retry: (() => void) | null }; // null when trying again wouldn't help
};

const UNCONFIRMED_REMOVAL_MESSAGE = "We couldn't confirm the file was removed. Refresh the page to check.";

// Resolves to whether the file is gone, and tells the seller why when it isn't.
export const removeBundleFile = async (bundleId: string, file: { file_id: string } | { url: string }) => {
  try {
    const response = await request({
      method: "POST",
      accept: "json",
      url: Routes.remove_file_bundle_product_path(bundleId),
      data: file,
    });
    const json = cast<{ success?: boolean; error_message?: string; error?: string }>(
      await response.json().catch(() => ({})),
    );
    if (response.ok && json.success === true) return true;
    // JSON refusals (Pundit's uses `error`) precede any write or follow its rollback; anything else is unconfirmed.
    const refusal = response.ok ? null : (json.error_message ?? json.error ?? null);
    showAlert(refusal ?? UNCONFIRMED_REMOVAL_MESSAGE, "error");
  } catch (e) {
    assertResponseError(e);
    // request() throws on 5xx and lost connections, which can follow a committed deletion; a 429 is refused up front.
    showAlert(e instanceof RateLimitError ? e.message : UNCONFIRMED_REMOVAL_MESSAGE, "error");
  }
  return false;
};

type RetainedFilesEditorProps = {
  bundleId: string;
  files: RetainedFile[];
  onRemoved: (id: string) => void;
  // Set on the Content tab, where the seller also adds files. The Product tab only lists what a converted product kept.
  uploads?: {
    items: FileUpload[];
    onPick: (input: HTMLInputElement) => void;
    onDiscard: (id: string) => void;
  };
};

// The bundle's own files, which ship with it on top of its products.
export const RetainedFilesEditor = ({ bundleId, files, onRemoved, uploads }: RetainedFilesEditorProps) => {
  const [pendingRemoval, setPendingRemoval] = React.useState<RetainedFile | null>(null);
  const [isRemoving, setIsRemoving] = React.useState(false);
  // Shown next to the list rather than as a page toast, and kept until dismissed: the row it replaces is gone.
  const [removedName, setRemovedName] = React.useState<string | null>(null);
  const headingId = React.useId();

  if (!uploads && files.length === 0 && removedName === null) return null;

  const removeFile = async (file: RetainedFile) => {
    setIsRemoving(true);
    setRemovedName(null);

    try {
      if (await removeBundleFile(bundleId, { file_id: file.id })) {
        onRemoved(file.id);
        setRemovedName(file.name);
      }
    } finally {
      setIsRemoving(false);
      setPendingRemoval(null);
    }
  };

  const describe = (file: RetainedFile) => [file.filetype?.toUpperCase(), file.size].filter(Boolean).join(" · ");

  const rowClassName = classNames("flex items-center justify-between gap-3", uploads && "flex-wrap p-4");
  const rowTextClassName = classNames("grid min-w-0 flex-1 gap-1", uploads && "basis-48");

  return (
    <section className={uploads ? "grid gap-4" : "grid gap-8 border-t border-border p-4 md:p-8"}>
      <div className="grid gap-2">
        <h2 id={headingId}>Files</h2>
        <FieldsetDescription>
          {uploads
            ? "All buyers get the files you add here, including past buyers. The files appear above the products."
            : "Every buyer gets these files along with the products in this bundle. A product converted into a bundle keeps the files it had."}
        </FieldsetDescription>
      </div>
      {/* Mounted before any removal so the confirmation lands in an existing live region and is announced. */}
      <div role="status" className="contents">
        {removedName !== null ? (
          <Alert role="none" variant="success">
            <div className="flex items-start gap-2">
              <span className="min-w-0 flex-1 [overflow-wrap:anywhere]">Removed {removedName}.</span>
              <button
                type="button"
                aria-label="Dismiss"
                className="relative flex size-[1lh] shrink-0 cursor-pointer items-center justify-center text-muted all-unset before:absolute before:-inset-2 before:content-[''] hover:text-primary"
                onClick={() => setRemovedName(null)}
              >
                <X className="size-4" />
              </button>
            </div>
          </Alert>
        ) : null}
      </div>
      {files.length > 0 || uploads?.items.length ? (
        <ul
          aria-labelledby={headingId}
          className={
            uploads
              ? "grid divide-y divide-border rounded-sm border border-border bg-background pl-0"
              : "grid gap-3 pl-0"
          }
        >
          {files.map((file) => (
            <li key={file.id} className={rowClassName}>
              <div className={rowTextClassName}>
                <span className="[overflow-wrap:anywhere]">{file.name}</span>
                {describe(file) ? <span className="text-sm text-muted">{describe(file)}</span> : null}
              </div>
              <Button className="shrink-0" aria-label={`Remove ${file.name}`} onClick={() => setPendingRemoval(file)}>
                Remove
              </Button>
            </li>
          ))}
          {uploads?.items.map(({ id, file, status }) => {
            const name = FileUtils.getFileNameWithoutExtension(file.name);
            return (
              <li key={id} className={rowClassName}>
                <div className={rowTextClassName}>
                  <span className="[overflow-wrap:anywhere]">{name}</span>
                  {status.type === "failed" ? (
                    <span role="alert" className="text-sm text-danger-text">
                      {status.message}
                    </span>
                  ) : (
                    <span className="text-sm text-muted">
                      {status.type === "saving"
                        ? "Saving..."
                        : status.type === "removing"
                          ? "Removing..."
                          : status.progress
                            ? summarizeUploadProgress(status.progress.percent, status.progress.bitrate, file.size)
                            : "Waiting to upload..."}
                    </span>
                  )}
                </div>
                <div className="flex shrink-0 gap-2">
                  {status.type === "failed" && status.retry ? (
                    <Button aria-label={`Try again: ${name}`} onClick={status.retry}>
                      Try again
                    </Button>
                  ) : null}
                  {status.type === "uploading" ? (
                    <Button aria-label={`Cancel ${name}`} onClick={() => uploads.onDiscard(id)}>
                      Cancel
                    </Button>
                  ) : status.type === "failed" ? (
                    <Button aria-label={`Remove ${name}`} onClick={() => uploads.onDiscard(id)}>
                      Remove
                    </Button>
                  ) : null}
                </div>
              </li>
            );
          })}
        </ul>
      ) : null}
      {uploads ? <UploadFilesButton onPick={uploads.onPick} /> : null}
      {pendingRemoval ? (
        <Modal
          open
          allowClose={!isRemoving}
          onClose={() => setPendingRemoval(null)}
          title="Remove this file?"
          footer={
            <>
              <Button disabled={isRemoving} onClick={() => setPendingRemoval(null)}>
                Cancel
              </Button>
              <Button color="danger" disabled={isRemoving} onClick={() => void removeFile(pendingRemoval)}>
                {isRemoving ? "Removing..." : "Remove"}
              </Button>
            </>
          }
        >
          Buyers will no longer receive {pendingRemoval.name}. The products in this bundle are not affected, and you
          can't undo this.
        </Modal>
      ) : null}
    </section>
  );
};

const UploadFilesButton = ({ onPick }: { onPick: (input: HTMLInputElement) => void }) => {
  const inputRef = React.useRef<HTMLInputElement>(null);
  const [pickCount, setPickCount] = React.useState(0);

  return (
    <div>
      <input
        // A new input for each pick, because the last one can't be reset while its files upload (see snapshotPickedFile).
        key={pickCount}
        ref={inputRef}
        type="file"
        aria-label="Upload files"
        multiple
        hidden
        onChange={(evt) => {
          onPick(evt.target);
          setPickCount((count) => count + 1);
        }}
      />
      <Button onClick={() => inputRef.current?.click()}>
        <Paperclip className="size-5" />
        Upload files
      </Button>
    </div>
  );
};
