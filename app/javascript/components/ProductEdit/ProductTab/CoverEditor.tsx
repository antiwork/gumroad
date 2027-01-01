import { ArrowUp, Link as LinkIcon, Plus } from "@boxicons/react";
import classNames from "classnames";
import * as React from "react";
import { ReactSortable as Sortable } from "react-sortablejs";

import { CoverPayload, createCover, deleteCover } from "$app/data/covers";
import { AssetPreview } from "$app/parsers/product";
import { uploadErrorMessage, uploadFileWithRetry } from "$app/utils/directUpload";
import FileUtils from "$app/utils/file";
import { between } from "$app/utils/math";
import { isLikelyImageFile, prepareImageForUpload, heicDecodingLikely } from "$app/utils/prepareImageForUpload";
import { asyncVoid } from "$app/utils/promise";
import { assertResponseError } from "$app/utils/request";
import { snapshotPickedFiles } from "$app/utils/snapshotPickedFile";

import { Button } from "$app/components/Button";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { Popover, PopoverAnchor, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { Covers } from "$app/components/Product/Covers";
import { ProgressPie } from "$app/components/ProgressPie";
import { RemoveButton } from "$app/components/RemoveButton";
import { showAlert } from "$app/components/server-components/Alert";
import { Fieldset, FieldsetDescription } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Placeholder } from "$app/components/ui/Placeholder";
import { Tab, TabIcon, Tabs } from "$app/components/ui/Tabs";
import { useIsAboveBreakpoint } from "$app/components/useIsAboveBreakpoint";
import { WithTooltip } from "$app/components/WithTooltip";
const MAX_PREVIEW_COUNT = 15;

const ALLOWED_EXTENSIONS = ["jpeg", "jpg", "png", "gif", "mov", "m4v", "mpeg", "mpg", "mp4", "wmv"];
// Matches AssetPreview::MAX_IMAGE_FILE_SIZE on the server. Oversized images
// make cover variant processing slow enough to time out product page loads,
// so convert/resize in the browser before upload.
const MEGABYTE = 1024 * 1024;
const MAX_IMAGE_FILE_SIZE = 50 * MEGABYTE;
// Matches AssetPreview::MAX_VIDEO_FILE_SIZE on the server. Checked before upload because
// DirectUpload hashes the whole file in the browser first: a multi-GB video would spin for
// minutes with nothing sent and then fail.
const MAX_VIDEO_FILE_SIZE = 500 * MEGABYTE;

// Marks the remove button so the Sortable below can exclude it from the drag surface.
// A data attribute rather than a class: Tailwind classes on this button are styling the
// seller can reasonably expect to change, and a `filter` selector pointed at one of them
// would silently stop working the next time the button is restyled.
const REMOVE_COVER_ATTRIBUTE = "data-remove-cover";

export const CoverEditor = ({
  covers,
  setCovers,
  permalink,
}: {
  covers: AssetPreview[];
  setCovers: (covers: AssetPreview[]) => void;
  permalink: string;
}) => {
  const [activeCoverId, setActiveCoverId] = React.useState(covers[0]?.id ?? null);
  const [isUploaderOpen, setIsUploaderOpen] = React.useState(false);
  const [isUploading, setIsUploading] = React.useState(false);

  const canAddPreview = covers.length < MAX_PREVIEW_COUNT;

  const removeCover = async (id: string) => {
    try {
      const covers = await deleteCover(permalink, id);
      setCovers(covers);
    } catch (e) {
      assertResponseError(e);
      showAlert(e.message, "error");
    }
  };

  return (
    <section className="grid gap-8 border-t border-border p-4 md:p-8 mobile-app:gap-4">
      <header className="mobile-app:-mb-2">
        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center" }}>
          <h2>Cover</h2>
          <a href="/help/article/60-adding-a-cover-image" target="_blank" rel="noreferrer">
            Learn more
          </a>
        </div>
      </header>
      {covers.length === 0 ? (
        <Placeholder>
          <CoverUploader
            permalink={permalink}
            setCovers={setCovers}
            isUploading={isUploading}
            setIsUploading={setIsUploading}
          />
        </Placeholder>
      ) : (
        <div>
          <div
            style={{ display: "grid", gridTemplateColumns: "1fr auto", alignItems: "start", gap: "var(--spacer-4)" }}
          >
            {/* `filter` keeps the remove button out of the drag surface, and
                `preventOnFilter: false` is the half that actually fixes touch: SortableJS's
                default is to `preventDefault()` the filtered `touchstart`, which cancels the
                synthetic click the browser would otherwise emit — so on a phone the button
                rendered, highlighted, and did nothing. Both are needed; `filter` alone only
                stops the tap being read as a drag.
                See https://github.com/antiwork/gumroad-private/issues/1524 */}
            <Sortable
              animation={150}
              fallbackOnBody
              tag={CoversTabList}
              list={covers}
              setList={setCovers}
              filter={`[${REMOVE_COVER_ATTRIBUTE}]`}
              preventOnFilter={false}
            >
              {covers.map((cover) => (
                <CoverTab
                  key={cover.id}
                  cover={cover}
                  selected={activeCoverId === cover.id}
                  onClick={() => setActiveCoverId(cover.id)}
                  onRemove={() => void removeCover(cover.id)}
                />
              ))}
            </Sortable>

            <Popover
              open={isUploaderOpen}
              onOpenChange={(open) => {
                if (canAddPreview && !isUploading) setIsUploaderOpen(open);
              }}
            >
              <PopoverAnchor>
                <WithTooltip tip={canAddPreview ? null : "Maximum number of previews uploaded"}>
                  <PopoverTrigger disabled={!canAddPreview || isUploading} asChild>
                    <Button aria-label="Add cover">
                      <Plus className="size-5" />
                    </Button>
                  </PopoverTrigger>
                </WithTooltip>
              </PopoverAnchor>
              <PopoverContent sideOffset={4}>
                <div className="flex flex-col gap-4">
                  <CoverUploader
                    permalink={permalink}
                    setCovers={(covers) => {
                      setCovers(covers);
                      setIsUploaderOpen(false);
                    }}
                    isUploading={isUploading}
                    setIsUploading={setIsUploading}
                  />
                </div>
              </PopoverContent>
            </Popover>
          </div>
          <Covers covers={covers} activeCoverId={activeCoverId} setActiveCoverId={setActiveCoverId} />
        </div>
      )}
    </section>
  );
};

const CoverUploader = ({
  permalink,
  setCovers,
  isUploading,
  setIsUploading,
}: {
  permalink: string;
  setCovers: (covers: AssetPreview[]) => void;
  isUploading: boolean;
  setIsUploading: (isUploading: boolean) => void;
}) => {
  const [isSelecting, setIsSelecting] = React.useState(false);
  // null while the browser prepares the file (nothing sent yet), then 0..1 as bytes go out.
  const [uploadProgress, setUploadProgress] = React.useState<number | null>(null);

  const [uploader, setUploader] = React.useState<{ type: "url"; value: string } | null>(null);

  const uid = React.useId();

  const saveCover = async (coverPayload: CoverPayload) => {
    try {
      const covers = await createCover(permalink, coverPayload);
      setCovers(covers);
    } catch (e) {
      assertResponseError(e);
      showAlert(e.message, "error");
    }
  };

  return isSelecting ? (
    isUploading ? (
      <div className="grid justify-items-center gap-2">
        {uploadProgress === null || uploadProgress >= 1 ? (
          <>
            <LoadingSpinner className="size-20" />
            <span className="text-sm text-muted">
              {uploadProgress === null ? "Preparing upload…" : "Saving cover…"}
            </span>
          </>
        ) : (
          <>
            <ProgressPie progress={uploadProgress} className="size-20" aria-label="Upload progress" />
            <span className="text-sm text-muted">{Math.floor(uploadProgress * 100)}%</span>
          </>
        )}
      </div>
    ) : (
      <div style={{ width: "100%" }}>
        <Tabs variant="buttons">
          <Tab isSelected={false} asChild className="items-center">
            <label>
              <input
                type="file"
                className="sr-only"
                multiple
                accept={[
                  ...ALLOWED_EXTENSIONS.map((ext) => `.${ext}`),
                  "image/avif",
                  ...(heicDecodingLikely() ? [".heic", ".heif"] : []),
                ].join(",")}
                disabled={isUploading}
                onChange={asyncVoid(async (event) => {
                  const input = event.currentTarget;
                  const picked = input.files ? [...input.files] : [];
                  if (picked.length === 0) return;

                  // Resetting the input revokes the picked files in Chromium; on Android the
                  // later read in DirectUpload then fails with "Error reading <name>". Copy the
                  // files first and reset only once every upload has settled.
                  let files: File[];
                  try {
                    files = await snapshotPickedFiles(picked);
                  } catch {
                    input.value = "";
                    showAlert("Could not read the selected file.", "error");
                    return;
                  }

                  try {
                    const validFiles: File[] = [];
                    for (const file of files) {
                      if (isLikelyImageFile(file)) {
                        try {
                          const prepared = await prepareImageForUpload(file, { maxBytes: MAX_IMAGE_FILE_SIZE });
                          if (prepared.size > MAX_IMAGE_FILE_SIZE) {
                            showAlert(
                              `Cover images must be smaller than ${MAX_IMAGE_FILE_SIZE / MEGABYTE} MB. Please try another image.`,
                              "error",
                            );
                            continue;
                          }
                          validFiles.push(prepared);
                        } catch {
                          showAlert("Could not process that image.", "error");
                        }
                        continue;
                      }
                      if (!FileUtils.isFileNameExtensionAllowed(file.name, ALLOWED_EXTENSIONS)) {
                        showAlert("Invalid file type.", "error");
                        continue;
                      }
                      if (file.size > MAX_VIDEO_FILE_SIZE) {
                        showAlert(
                          `Cover videos must be smaller than ${MAX_VIDEO_FILE_SIZE / MEGABYTE} MB. To share a larger video, add it in the Content tab.`,
                          "error",
                        );
                        continue;
                      }
                      validFiles.push(file);
                    }
                    if (validFiles.length === 0) {
                      setIsSelecting(false);
                      return;
                    }

                    setIsUploading(true);
                    for (const file of validFiles) {
                      // One at a time: the progress bar shows one file, and covers keep the order they were picked in.
                      setUploadProgress(null);
                      await new Promise<void>((resolve) => {
                        uploadFileWithRetry(
                          file,
                          "/rails/active_storage/direct_uploads",
                          undefined,
                          setUploadProgress,
                        ).then(
                          (blob) => void saveCover({ type: "file", signedBlobId: blob.signed_id }).finally(resolve),
                          (error: unknown) => {
                            showAlert(uploadErrorMessage(error), "error");
                            resolve();
                          },
                        );
                      });
                    }
                    setIsUploading(false);
                    setUploadProgress(null);
                    setIsSelecting(false);
                  } finally {
                    input.value = "";
                  }
                })}
              />
              <TabIcon>
                <ArrowUp pack="filled" className="size-5" />
              </TabIcon>
              Computer files
            </label>
          </Tab>
          <Tab
            className="items-center"
            onClick={() =>
              setUploader((prevUploader) => (prevUploader?.type === "url" ? null : { type: "url", value: "" }))
            }
            isSelected={uploader?.type === "url"}
            aria-controls={`${uid}-url`}
          >
            <TabIcon>
              <LinkIcon className="size-5" />
            </TabIcon>
            External link
          </Tab>
        </Tabs>
        <Fieldset
          role="tabpanel"
          className={classNames("mt-4 rounded-sm border border-border p-4", uploader?.type !== "url" && "hidden")}
          id={`${uid}-url`}
        >
          {uploader?.type === "url" ? (
            <div className="flex gap-2">
              <Input
                type="url"
                placeholder="https://"
                value={uploader.value}
                onChange={(evt) => setUploader({ ...uploader, value: evt.target.value })}
              />
              <Button
                color="primary"
                onClick={() => {
                  setIsUploading(true);
                  void saveCover({ type: "url", url: uploader.value }).finally(() => {
                    setIsUploading(false);
                    setIsSelecting(false);
                    setUploader(null);
                  });
                }}
                aria-label="Upload"
              >
                <Plus pack="filled" className="size-5" />
              </Button>
            </div>
          ) : null}
          <FieldsetDescription>We support media from sites such as YouTube, Vimeo, and Soundcloud.</FieldsetDescription>
        </Fieldset>
      </div>
    )
  ) : (
    <>
      <Button color="primary" onClick={() => setIsSelecting(true)}>
        <Plus pack="filled" className="size-5" /> Upload images or videos
      </Button>
      Wide, square, and tall images all work. Use one that is at least 1280 pixels on its longest side.
    </>
  );
};

const CoversTabList = React.forwardRef<HTMLDivElement, React.HTMLProps<HTMLDivElement>>((props, ref) => (
  <Tabs
    variant="buttons"
    aria-label="Product covers"
    {...props}
    className="-mt-3 !auto-cols-max grid-flow-col overflow-x-auto pt-3 pb-4 pl-1"
    ref={ref}
  >
    {props.children}
  </Tabs>
));
CoversTabList.displayName = "CoversTabList";

const CoverTab = ({
  cover,
  selected,
  onClick,
  onRemove,
}: {
  cover: AssetPreview;
  selected: boolean;
  onClick: () => void;
  onRemove: () => void;
}) => {
  const isDesktop = useIsAboveBreakpoint("lg");
  const [showDelete, setShowDelete] = React.useState(false);

  const hasThumbnail = cover.type !== "video" && (cover.type !== "oembed" || cover.thumbnail != null);

  return (
    <Tab
      isSelected={selected}
      onClick={onClick}
      className={classNames("relative cursor-move", { "p-0": hasThumbnail })}
      onMouseEnter={() => setShowDelete(true)}
      onMouseLeave={() => setShowDelete(false)}
    >
      {hasThumbnail ? (
        <img
          src={cover.thumbnail || cover.url}
          width={
            cover.width !== null && cover.height !== null
              ? calculateMiniatureWidth(cover.width, cover.height)
              : undefined
          }
        />
      ) : (
        <span>{cover.type === "oembed" ? "📺" : cover.type === "video" ? "📼" : "📦"}</span>
      )}

      {showDelete || !isDesktop ? (
        <RemoveButton
          {...{ [REMOVE_COVER_ATTRIBUTE]: "" }}
          onClick={(evt) => {
            evt.stopPropagation();
            onRemove();
          }}
          style={{ position: "absolute", top: 0, right: 0, transform: "translate(50%, -50%)" }}
          aria-label="Remove cover"
        />
      ) : null}
    </Tab>
  );
};

const MIN_ITEM_WIDTH = 60;
const MAX_ITEM_WIDTH = 76;
const ITEM_HEIGHT = 50;
const calculateMiniatureWidth = (contentWidth: number, contentHeight: number) => {
  // To calculate the width of the miniature, we will:
  // - calculate its width based on miniature row height and aspect ratio of the content
  // - multiply that by 1.1 to "widen" the miniature a little
  // - make sure the width is between MIN_ITEM_WIDTH and MAX_ITEM_WIDTH
  const ratio = contentWidth / contentHeight;
  const width = Math.round(ratio * ITEM_HEIGHT);
  return between(width * 1.1, MIN_ITEM_WIDTH, MAX_ITEM_WIDTH);
};
