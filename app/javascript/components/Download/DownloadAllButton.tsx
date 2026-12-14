import { ChevronDown, Dropbox as DropboxIcon, FileCode } from "@boxicons/react";
import * as React from "react";

import { getFolderArchiveDownloadUrl, postArchiveFailedMessage } from "$app/data/products";
import { asyncVoid } from "$app/utils/promise";
import { assertResponseError } from "$app/utils/request";

import { Button } from "$app/components/Button";
import { startZipDownload } from "$app/components/Download/ZipDownloads";
import { Popover, PopoverAnchor, PopoverClose, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { showAlert } from "$app/components/server-components/Alert";

type Props = {
  name: string;
  zip_path: string;
  // Signed when asked for, so a page view signs nothing.
  getDropboxFiles: () => Promise<{ url: string; filename: string | null }[]>;
};

export const DownloadAllButton = ({ name, zip_path, getDropboxFiles }: Props) => {
  const triggerRef = React.useRef<HTMLButtonElement>(null);
  const [isSaving, setIsSaving] = React.useState(false);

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
          <Button
            disabled={isSaving}
            onClick={asyncVoid(async () => {
              setIsSaving(true);
              try {
                const files = await getDropboxFiles();
                if (files.length > 0) Dropbox.save({ files });
                else showAlert("We couldn't get the files for Dropbox. Please try again.", "error");
              } catch (e) {
                assertResponseError(e);
                showAlert(e.message, "error");
              } finally {
                setIsSaving(false);
              }
            })}
          >
            <DropboxIcon pack="brands" className="size-5" />
            Save to Dropbox
          </Button>
        </div>
      </PopoverContent>
    </Popover>
  );
};
