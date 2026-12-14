import { ChevronDown, Dropbox as DropboxIcon, FileCode } from "@boxicons/react";
import * as React from "react";

import { getFolderArchiveDownloadUrl, postArchiveFailedMessage } from "$app/data/products";
import { asyncVoid } from "$app/utils/promise";
import { ResponseError } from "$app/utils/request";

import { Button } from "$app/components/Button";
import { startZipDownload } from "$app/components/Download/ZipDownloads";
import { Popover, PopoverAnchor, PopoverClose, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { showAlert } from "$app/components/server-components/Alert";

type FileLink = { url: string; filename: string | null };

type Props = {
  name: string;
  zip_path: string;
  // Signed when asked for, so a page view signs nothing.
  getDropboxFiles: () => Promise<FileLink[]>;
};

export const DownloadAllButton = ({ name, zip_path, getDropboxFiles }: Props) => {
  const triggerRef = React.useRef<HTMLButtonElement>(null);
  const dropbox = useDropboxSave(getDropboxFiles);

  return (
    <Popover>
      <PopoverAnchor>
        <PopoverTrigger asChild>
          <Button ref={triggerRef}>
            Download all
            <ChevronDown className="size-5" />
          </Button>
        </PopoverTrigger>
      </PopoverAnchor>
      <PopoverContent sideOffset={4}>
        <div className="grid gap-2">
          <PopoverClose asChild>
            <Button
              onClick={() =>
                startZipDownload({
                  id: zip_path,
                  name,
                  fetchStatus: (signal) => getFolderArchiveDownloadUrl(zip_path, signal),
                  failedMessage: postArchiveFailedMessage,
                  returnFocusTo: triggerRef.current,
                })
              }
            >
              <FileCode pack="filled" className="size-5" />
              Download as ZIP
            </Button>
          </PopoverClose>
          <Button ref={dropbox.button} disabled={dropbox.busy} onClick={dropbox.save}>
            <DropboxIcon pack="brands" className="size-5" />
            {dropbox.label}
          </Button>
        </div>
      </PopoverContent>
    </Popover>
  );
};

// https://docs.dropboxapi.com/dropbox-api/docs/pre-built-components/saver
const DROPBOX_FILE_LIMIT = 100;
// SignedUrlHelper grants at least ten minutes. Leave Dropbox time to fetch the files.
const REFRESH_AFTER_MS = 5 * 60 * 1000;
type DropboxBatch = { files: FileLink[]; index: number; requestedAt: number };

const sameFiles = (previous: FileLink[], current: FileLink[]) =>
  previous.length === current.length &&
  previous.every(({ filename, url }, i) => {
    const file = current[i];
    if (!file || file.filename !== filename) return false;
    return filename === null ? url === file.url : url.split("?")[0] === file.url.split("?")[0];
  });

const useDropboxSave = (getDropboxFiles: Props["getDropboxFiles"]) => {
  const button = React.useRef<HTMLButtonElement>(null);
  const [batch, setBatch] = React.useState<DropboxBatch | null>(null);
  const [busy, setBusy] = React.useState(false);

  const save = asyncVoid(async () => {
    if (typeof Dropbox === "undefined") {
      showAlert("Dropbox is unavailable. Please try again.", "error");
      return;
    }

    setBusy(true);
    try {
      const clicked = button.current;
      const now = Date.now();
      const cached = batch && now - batch.requestedAt < REFRESH_AFTER_MS ? batch : null;
      const requestedAt = cached?.requestedAt ?? now;
      const files = cached?.files ?? (await getDropboxFiles());
      if (button.current !== clicked) {
        setBusy(false);
        return;
      }
      if (batch && !cached && !sameFiles(batch.files, files)) {
        setBatch(null);
        throw new ResponseError("The post's files changed. Please start the Dropbox save again.");
      }
      if (!files.length) throw new ResponseError("We couldn't get the files for Dropbox. Please try again.");

      // Each group needs a click. A slow request can also outlast the click that started it.
      const active = "userActivation" in navigator && navigator.userActivation.isActive;
      const index = batch?.index ?? 0;
      if ((!cached && !active) || (!batch && files.length > DROPBOX_FILE_LIMIT)) {
        setBatch({ files, index, requestedAt });
        setBusy(false);
        return;
      }

      const start = index * DROPBOX_FILE_LIMIT;
      const end = start + DROPBOX_FILE_LIMIT;
      Dropbox.save({
        files: files.slice(start, end),
        success: () => {
          setBatch(end < files.length ? { files, index: index + 1, requestedAt } : null);
          setBusy(false);
        },
        cancel: () => setBusy(false),
        error: () => {
          setBusy(false);
          showAlert("Dropbox couldn't save the files. Please try again.", "error");
        },
      });
    } catch (e) {
      setBusy(false);
      showAlert(e instanceof ResponseError ? e.message : "Dropbox couldn't save the files. Please try again.", "error");
    }
  });

  const total = batch ? Math.ceil(batch.files.length / DROPBOX_FILE_LIMIT) : 0;
  let label = "Save to Dropbox";
  if (batch) label = total > 1 ? `Save to Dropbox (${batch.index + 1} of ${total})` : "Continue to Dropbox";
  return { button, busy, save, label };
};
