import { ArrowUp, ChevronDown, ChevronUp, Folder, FolderPlus, Fullscreen, FullscreenExit } from "@boxicons/react";
import { DirectUpload } from "@rails/activestorage";
import { Editor, findChildren, Node as TiptapNode } from "@tiptap/core";
import { DOMSerializer, DOMParser as ProseMirrorDOMParser } from "@tiptap/pm/model";
import { NodeSelection, Plugin } from "@tiptap/pm/state";
import { NodeViewProps, NodeViewWrapper, ReactNodeViewRenderer } from "@tiptap/react";
import cx from "classnames";
import * as React from "react";

import { cancelDropboxFileUpload } from "$app/data/dropbox_upload";
import { assertDefined } from "$app/utils/assert";
import { deployedAgo } from "$app/utils/date";
import FileUtils from "$app/utils/file";
import { assertString } from "$app/utils/guards";
import { getMimeType } from "$app/utils/mimetypes";
import { canvasToBlob, drawToCanvas, loadImageElement } from "$app/utils/prepareImageForUpload";
import { summarizeUploadProgress } from "$app/utils/summarizeUploadProgress";
import { videoFrameIsPortrait, videoFrameStyle } from "$app/utils/videoFrame";
import { createPlayer, type VideoPlayer } from "$app/utils/videoPlayer";

import { AudioPlayer } from "$app/components/AudioPlayer";
import { Button, buttonVariants, NavigationButton } from "$app/components/Button";
import { connectedFileRowClassName } from "$app/components/Download/RichContent";
import { useEvaporateUploader } from "$app/components/EvaporateUploader";
import { FileRowContent } from "$app/components/FileRowContent";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { PlayVideoIcon } from "$app/components/PlayVideoIcon";
import { Popover, PopoverAnchor, PopoverClose, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import {
  FileEmbedGroup,
  titleWithFallback,
  useFilesInGroup,
} from "$app/components/ProductEdit/ContentTab/FileEmbedGroup";
import { VersionHistoryButton } from "$app/components/ProductEdit/ContentTab/VersionHistoryButton";
import { FileEntry, ThumbnailFile, useProductEditContext } from "$app/components/ProductEdit/state";
import { useS3UploadConfig } from "$app/components/S3UploadConfig";
import { Separator } from "$app/components/Separator";
import { showAlert } from "$app/components/server-components/Alert";
import { SubtitleList } from "$app/components/SubtitleList";
import { SubtitleFile } from "$app/components/SubtitleList/Row";
import { SubtitleUploadBox } from "$app/components/SubtitleUploadBox";
import { NodeActionsMenu, NodeActionsWrapper } from "$app/components/TiptapExtensions/NodeActionsMenu";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { LinkButton } from "$app/components/ui/LinkButton";
import { Menu, MenuItem } from "$app/components/ui/Menu";
import { Pill } from "$app/components/ui/Pill";
import { Placeholder } from "$app/components/ui/Placeholder";
import { Row, RowActions, RowContent, RowDetails } from "$app/components/ui/Rows";
import { Select } from "$app/components/ui/Select";
import { Switch } from "$app/components/ui/Switch";
import { Textarea } from "$app/components/ui/Textarea";
import { WithTooltip } from "$app/components/WithTooltip";

import { useNodeVisibility } from "./useNodeVisibility";

export const getDownloadUrl = (productId: string, file: FileEntry) =>
  file.extension === "URL" || file.status.type === "removed"
    ? null
    : file.status.type === "unsaved"
      ? file.status.url
      : Routes.download_product_files_path(productId, { product_file_ids: [file.id] });

// A saved PDF opens in the reader a buyer gets, so a seller can tell two files apart without downloading them.
export const getViewUrl = (productId: string, file: FileEntry) =>
  file.is_pdf && (file.status.type === "saved" || file.status.type === "existing")
    ? Routes.read_product_file_path(productId, file.id)
    : null;

export const getDraggedFileEmbed = (editor: Editor) => {
  const draggedNode = editor.view.dragging?.slice.content.firstChild;
  return draggedNode?.type.name === FileEmbed.name ? draggedNode : null;
};

const DEFAULT_FILE_ROW_HEIGHT = 82;
// Large enough for the buyer's row thumbnail on a 3x screen; View loads the original.
const IMAGE_THUMBNAIL_MAX_SIDE = 384;
// The load event only reads the header; drawImage decodes the pixels, so this check runs first.
// Decoding a larger texture can exhaust the tab's memory; those rows keep the icon.
const IMAGE_THUMBNAIL_MAX_SOURCE_PIXELS = 8192 * 8192;
const PENDING_THUMBNAIL: ThumbnailFile = { url: "", signed_id: "", status: { type: "uploading" } };
// One decode at a time, so dropping a folder of large textures does not decode them all at once.
let imageThumbnailQueue: Promise<unknown> = Promise.resolve();
const enqueueImageThumbnail = <T,>(task: () => Promise<T>) => {
  const run = imageThumbnailQueue.then(task);
  imageThumbnailQueue = run.then(
    () => undefined,
    () => undefined,
  );
  return run;
};

const FileEmbedNodeView = ({
  node,
  editor,
  getPos,
  updateAttributes,
  config,
}: NodeViewProps & { config: FileEmbedConfig | undefined }) => {
  if (!node.attrs.id) return;

  const { ref, visible, lastHeight } = useNodeVisibility(DEFAULT_FILE_ROW_HEIGHT);
  const { id, updateProduct, filesById, pdfReaderControlsEnabled } = useProductEditContext();
  const uid = React.useId();
  const [expanded, setExpanded] = React.useState(false);
  const [isDropZone, setIsDropZone] = React.useState(false);
  const [loadingVideo, setLoadingVideo] = React.useState(false);
  const [showingVideoPlayer, setShowingVideoPlayer] = React.useState(false);
  const [showingAudioDrawer, setShowingAudioDrawer] = React.useState(false);
  const retryInputRef = React.useRef<HTMLInputElement>(null);
  const uploader = assertDefined(useEvaporateUploader());
  const s3UploadConfig = useS3UploadConfig();

  const file = filesById.get(String(node.attrs.id));
  const downloadUrl = file && getDownloadUrl(id, file);
  const viewUrl = file && getViewUrl(id, file);
  // The server answers this for a saved file; a file still uploading answers for itself, so the
  // switch never appears where the backend would ignore it (ProductFile#can_disable_downloads?).
  const canDisableDownloads = file
    ? (file.can_disable_downloads ??
      (file.is_streamable || FileUtils.isBrowserReadableDocument(file.extension, file.file_size)))
    : false;
  // A document the reader can't serve — an EPUB over the size limit — is the one case where the
  // switch has nothing to offer, so it stays visible and disabled with the reason: hiding it for
  // one document and not the next on the same product reads as a missing control.
  const downloadsUnavailableForDocument = Boolean(
    file && !canDisableDownloads && (file.is_pdf || file.extension === "EPUB"),
  );

  // With downloads disabled, the switch controls only Kindle. See ProductFile#can_send_to_kindle?.
  const canSendToKindle = file?.file_size != null && file.file_size < 15_500_000;

  const playerRef = React.useRef<VideoPlayer | null>(null);
  const subtitleUploadSettled = React.useRef(new Map<string, () => void>());
  const uploadedSubtitleFiles =
    file?.subtitle_files.filter(
      (subtitle) => subtitle.status.type !== "unsaved" || subtitle.status.uploadStatus.type === "uploaded",
    ) ?? [];
  React.useEffect(() => {
    if (!downloadUrl || !showingVideoPlayer) return;
    void createPlayer(`${uid}-video`, {
      playlist: [
        {
          sources: [{ file: downloadUrl, type: file.extension?.toLowerCase() }],
          tracks: uploadedSubtitleFiles.map((subtitleFile) => ({
            file: subtitleFile.signed_url,
            label: subtitleFile.language,
            kind: "captions",
          })),
        },
      ],
    }).then((player) => {
      const play = (playerRef.current?.getState() ?? "playing") === "playing";
      const position = playerRef.current?.getPosition();
      playerRef.current = player;
      player
        .on("ready", () => {
          if (play) playerRef.current?.play();
          if (position) playerRef.current?.seek(position);
        })
        .on("complete", () => {
          setShowingVideoPlayer(false);
          playerRef.current = null;
        });
    });
  }, [showingVideoPlayer, JSON.stringify(uploadedSubtitleFiles.map((subtitle) => subtitle.url))]);

  // Shapes every preview box below to the video's own ratio, so a portrait video
  // the seller filmed on a phone looks the same here as it will for their buyers.
  // Undefined when we have no dimensions, leaving the default 16:9 box.
  const frameStyle = file ? videoFrameStyle(file) : undefined;

  const generateThumbnail = () => {
    if (!downloadUrl || file.thumbnail) return;

    setLoadingVideo(true);

    const video = document.createElement("video");
    video.src = downloadUrl;
    video.setAttribute("crossorigin", "anonymous");
    // Delay to work around a bug in Safari which otherwise captures a black/empty thumbnail
    video.onloadedmetadata = () => setTimeout(() => (video.currentTime = 1), 100);
    video.onseeked = () => {
      const canvas = document.createElement("canvas");
      canvas.width = video.videoWidth;
      canvas.height = video.videoHeight;
      const ctx = assertDefined(canvas.getContext("2d"));
      ctx.drawImage(video, 0, 0, canvas.width, canvas.height);
      canvas.toBlob(
        (blob) => {
          setLoadingVideo(false);
          if (blob)
            uploadThumbnail(
              new File([blob], "thumbnail.jpg"),
              file.status.type === "unsaved" ? file.status.url : undefined,
            );
          video.remove();
          canvas.remove();
        },
        "image/jpeg",
        0.5,
      );
    };
  };
  // Without a thumbnail the row keeps its file icon, so a failure here needs no alert.
  const generateImageThumbnail = (localFileUrl: string, extension: string) => {
    // Pending from the start: a queued thumbnail must also hold Save.
    setGeneratedThumbnail(localFileUrl, PENDING_THUMBNAIL);
    // PNG keeps the alpha channel that UV maps and decals depend on.
    const isJpeg = ["JPG", "JPEG"].includes(extension.toUpperCase());
    const type = isJpeg ? "image/jpeg" : "image/png";
    enqueueImageThumbnail(async () => {
      const image = await loadImageElement(localFileUrl);
      const { naturalWidth: width, naturalHeight: height } = image;
      if (width * height > IMAGE_THUMBNAIL_MAX_SOURCE_PIXELS) return null;
      const scale = Math.min(1, IMAGE_THUMBNAIL_MAX_SIDE / Math.max(width, height));
      const canvas = drawToCanvas(
        image,
        Math.max(1, Math.round(width * scale)),
        Math.max(1, Math.round(height * scale)),
      );
      // Drops the full-size decode now instead of at the next GC, before the next queued image.
      image.src = "";
      return canvasToBlob(canvas, type, 0.85);
    })
      .then((blob) =>
        blob
          ? uploadThumbnail(new File([blob], isJpeg ? "thumbnail.jpg" : "thumbnail.png", { type }), localFileUrl)
          : setGeneratedThumbnail(localFileUrl, null),
      )
      .catch(() => setGeneratedThumbnail(localFileUrl, null));
  };
  // not using the built-in deleteNode here as that one does not delete empty parent nodes
  const deleteNode = () => {
    queueMicrotask(() => {
      const pos = getPos();
      // eslint-disable-next-line @typescript-eslint/no-unnecessary-condition -- Tiptap types are wrong
      if (pos == null) return;
      const tr = editor.state.tr;
      const mappedPos = tr.mapping.map(pos);
      tr.deleteRange(mappedPos, mappedPos + node.nodeSize);
      editor.view.dispatch(tr);
    });
  };
  const fileExists = file && file.status.type !== "removed";
  const uploadFailed = file?.status.type === "unsaved" && file.status.uploadStatus.type === "failed";
  // Its edits would be discarded, and it must not reopen by itself after "Upload again".
  React.useEffect(() => {
    if (uploadFailed) setExpanded(false);
  }, [uploadFailed]);
  // "Upload again" keeps the status type but brings a new local file to thumbnail.
  const localFileUrl = file?.status.type === "unsaved" ? file.status.url : null;
  React.useEffect(() => {
    if (file?.status.type !== "unsaved" || file.status.uploadStatus.type !== "uploading") return;
    if (file.is_streamable) generateThumbnail();
    else if (!file.thumbnail && file.extension && FileUtils.isBrowserRenderableImage(file.extension))
      generateImageThumbnail(file.status.url, file.extension);
  }, [file?.status.type, localFileUrl]);

  const pos = getPos();
  // eslint-disable-next-line @typescript-eslint/no-unnecessary-condition -- Tiptap types are wrong
  const parentNode = pos == null ? null : editor.state.doc.resolve(pos).parent;
  // The `selected` prop from Tiptap also returns true when the parent folder is selected,
  // but we only want to show the outline when this exact node is selected
  const selected = editor.state.selection instanceof NodeSelection && editor.state.selection.node === node;
  const fileEmbedGroups = React.useMemo(
    () =>
      findChildren(editor.state.doc, ({ type }) => type.name === FileEmbedGroup.name).flatMap(({ node: groupNode }) =>
        groupNode === parentNode
          ? []
          : [{ uid: assertString(groupNode.attrs.uid), name: titleWithFallback(groupNode.attrs.name) }],
      ),
    [selected],
  );

  const isInGroup = parentNode?.type.name === FileEmbedGroup.name;
  const { hasStreamable } = useFilesInGroup(parentNode, filesById);
  const isConnectedRow = isInGroup && !hasStreamable;
  const isLastInGroup = node === parentNode?.content.lastChild;

  if (!fileExists) return <NodeViewWrapper ref={ref} contentEditable={false} />;

  const updateFile = (data: Partial<FileEntry>) =>
    updateProduct((product) => {
      product.files = product.files.map((existing) => (existing.id === file.id ? { ...existing, ...data } : existing));
    });

  // A thumbnail generated from a failed attempt must not land on the file that "Upload again" brought in.
  const setGeneratedThumbnail = (generatedFrom: string, thumbnail: ThumbnailFile | null) =>
    updateProduct((product) => {
      product.files = product.files.map((existing) =>
        existing.id === file.id && existing.status.type === "unsaved" && existing.status.url === generatedFrom
          ? { ...existing, thumbnail }
          : existing,
      );
    });

  const uploadThumbnail = (thumbnail: File, generatedFrom?: string) => {
    if (thumbnail.size > 5 * 1024 * 1024) {
      if (generatedFrom != null) setGeneratedThumbnail(generatedFrom, null);
      return showAlert(
        "Could not process your thumbnail, please upload an image with size smaller than 5 MB.",
        "error",
      );
    }

    setLoadingVideo(true);
    if (generatedFrom != null) setGeneratedThumbnail(generatedFrom, PENDING_THUMBNAIL);
    const upload = new DirectUpload(thumbnail, Routes.rails_direct_uploads_path());
    upload.create((error, blob) => {
      setLoadingVideo(false);
      if (error) {
        if (generatedFrom != null) setGeneratedThumbnail(generatedFrom, null);
        return showAlert(error.message, "error");
      }
      const uploaded: FileEntry["thumbnail"] = {
        url: Routes.s3_utility_cdn_url_for_blob_path({ key: blob.key }),
        signed_id: blob.signed_id,
        status: { type: "unsaved" },
      };
      if (generatedFrom == null) updateFile({ thumbnail: uploaded });
      else setGeneratedThumbnail(generatedFrom, uploaded);
    });
  };

  if (!visible)
    return (
      <NodeViewWrapper ref={ref} contentEditable={false}>
        <div style={{ height: lastHeight.current }} />
      </NodeViewWrapper>
    );

  const isFailedUpload = file.status.type === "unsaved" && file.status.uploadStatus.type === "failed";
  const hasPreview = file.is_streamable && !node.attrs.collapsed && !isFailedUpload;
  // Product state outlives this node view, so a remount mid-upload still shows the spinner.
  const isThumbnailLoading = loadingVideo || file.thumbnail?.status.type === "uploading";
  const imageThumbnailUrl =
    !isFailedUpload && FileUtils.isBrowserRenderableImage(file.extension) ? file.thumbnail?.url : null;
  const isComplete = !(
    (file.status.type === "unsaved" && file.status.uploadStatus.type === "uploading") ||
    (file.status.type === "dropbox" && file.status.uploadState === "in_progress")
  );
  const uploadProgress =
    file.status.type === "unsaved" && file.status.uploadStatus.type === "uploading"
      ? file.status.uploadStatus.progress
      : null;
  const onCancel = () => {
    deleteNode();
    uploader.cancelUpload(`file_${file.id}`);
    config?.onUploadCancelled?.(file.id);
    if (file.status.type === "dropbox") void cancelDropboxFileUpload(file.id);
    updateProduct((product) => {
      product.files = product.files.filter((f) => f.id !== file.id);
    });
  };

  const setDragOver = (value: boolean) => {
    // Prevent dropcursor showing up around file embed rather than inside
    editor.view.dom.querySelector(".drop-cursor")?.classList.toggle("hidden", value);
    setIsDropZone(value);
  };

  const shouldIgnoreFileGroupingAt = (clientY: number) => {
    if (!ref.current) return false;

    const threshold = 10;
    const { top, bottom } = ref.current.getBoundingClientRect();
    return clientY < top + threshold || clientY > bottom - threshold;
  };

  const onThumbnailSelected = (files: FileList | null) => {
    const thumbnail = files?.[0];
    if (thumbnail) uploadThumbnail(thumbnail);
  };
  const thumbnailInput = (
    <input
      type="file"
      className="sr-only"
      accept=".jpg,.jpeg,.png,.gif"
      onChange={(e) => onThumbnailSelected(e.target.files)}
    />
  );

  const settleSubtitleUpload = (url: string) => {
    subtitleUploadSettled.current.get(url)?.();
    subtitleUploadSettled.current.delete(url);
  };
  const dropFailedSubtitle = (url: string) => {
    updateProduct((product) => {
      product.files = product.files.map((existing) =>
        existing.id === file.id
          ? { ...existing, subtitle_files: existing.subtitle_files.filter((subtitle) => subtitle.url !== url) }
          : existing,
      );
    });
  };
  const removeSubtitle = (url: string) => {
    if (subtitleUploadSettled.current.has(url)) {
      uploader.cancelUpload(`subtitles_for_${file.id}__${url}`);
      settleSubtitleUpload(url);
    }
    updateFile({ subtitle_files: file.subtitle_files.filter((subtitle) => subtitle.url !== url) });
  };
  const uploadSubtitles = (files: File[]) => {
    const pending: Promise<void>[] = [];
    for (const subtitleFile of files) {
      const mimeType = getMimeType(subtitleFile.name);
      const extension = FileUtils.getFileExtension(subtitleFile.name).toUpperCase();
      const fileName = FileUtils.getFileNameWithoutExtension(subtitleFile.name);
      const fileSize = subtitleFile.size;
      const id = FileUtils.generateGuid();
      const { s3key, fileUrl } = s3UploadConfig.generateS3KeyForUpload(id, subtitleFile.name);

      const subtitleEntry: SubtitleFile = {
        file_name: fileName,
        extension,
        language: "English",
        file_size: fileSize,
        url: fileUrl,
        signed_url: URL.createObjectURL(subtitleFile),
        status: { type: "unsaved", uploadStatus: { type: "uploading", progress: { percent: 0, bitrate: 0 } } },
      };

      updateProduct((product) => {
        product.files = product.files.map((existing) =>
          existing.id === file.id
            ? { ...existing, subtitle_files: [...existing.subtitle_files, subtitleEntry] }
            : existing,
        );
      });

      pending.push(
        new Promise<void>((resolve) => {
          subtitleUploadSettled.current.set(subtitleEntry.url, resolve);
          const status = uploader.scheduleUpload({
            cancellationKey: `subtitles_for_${file.id}__${subtitleEntry.url}`,
            name: s3key,
            file: subtitleFile,
            mimeType,
            onComplete: () => {
              subtitleEntry.status = { type: "unsaved", uploadStatus: { type: "uploaded" } };
              updateFile({});
              settleSubtitleUpload(subtitleEntry.url);
            },
            onError: () => {
              showAlert("Subtitle upload failed.", "error");
              uploader.cancelUpload(`subtitles_for_${file.id}__${subtitleEntry.url}`);
              dropFailedSubtitle(subtitleEntry.url);
              settleSubtitleUpload(subtitleEntry.url);
            },
            onProgress: (progress) => {
              subtitleEntry.status = { type: "unsaved", uploadStatus: { type: "uploading", progress } };
              updateFile({});
            },
          });

          if (typeof status === "string") {
            // status contains error string if any, otherwise index of file in array
            showAlert(status, "error");
            dropFailedSubtitle(subtitleEntry.url);
            settleSubtitleUpload(subtitleEntry.url);
          }
        }),
      );
    }
    return Promise.all(pending);
  };

  const folderAction = {
    item: () => (
      <>
        <Folder pack="filled" className="size-5" />
        <span>Move to folder...</span>
      </>
    ),
    menu: () => (
      <>
        {parentNode?.childCount === 1 ? null : (
          <MenuItem
            onClick={() =>
              editor.commands.moveFileEmbedToGroup({ fileUid: assertString(node.attrs.uid), groupUid: null })
            }
          >
            <FolderPlus className="size-5" />
            <span>New folder</span>
          </MenuItem>
        )}
        {fileEmbedGroups.map(({ uid, name }) => (
          <MenuItem
            key={uid}
            onClick={() => {
              editor.commands.moveFileEmbedToGroup({ fileUid: assertString(node.attrs.uid), groupUid: uid });

              const fileName = file.display_name;
              if (fileName) showAlert(`Moved "${fileName}" to "${name}".`, "success");
            }}
          >
            <Folder pack="filled" className="size-5" />
            <span>{name || "Untitled"}</span>
          </MenuItem>
        ))}
      </>
    ),
  };

  return (
    <NodeViewWrapper
      ref={ref}
      onDragOver={(e: DragEvent) => {
        const draggedFileEmbed = getDraggedFileEmbed(editor);
        setDragOver(
          !isInGroup && !!draggedFileEmbed && draggedFileEmbed !== node && !shouldIgnoreFileGroupingAt(e.clientY),
        );
      }}
      onDragLeave={(e: DragEvent) => {
        // dragleave events are fired when moving the cursor between sub-elements
        const isMovedToChild =
          e.relatedTarget instanceof Element &&
          e.currentTarget instanceof Element &&
          e.currentTarget.contains(e.relatedTarget);
        if (!isMovedToChild) setDragOver(false);
      }}
      onDrop={(event: DragEvent) => {
        setDragOver(false);
        const dragged = getDraggedFileEmbed(editor);
        if (!isDropZone || !dragged) return;
        const pos = getPos();
        const doc = editor.state.doc;
        const range = doc.resolve(pos).blockRange(doc.resolve(pos + node.nodeSize));
        if (!range) return;
        const targetNode = assertDefined(editor.view.state.schema.nodes[FileEmbed.name]).create(node.attrs);
        // These commands delete the dragged node and this row before the group is inserted, so
        // the group's position has to be read from that same transaction. Read from the original
        // one and it can land after, or inside, whatever moved into the row's place.
        const insertion = { content: [targetNode, dragged], pos };
        editor
          .chain()
          .command(({ tr }) => {
            tr.deleteSelection();
            insertion.pos = tr.mapping.map(pos);
            tr.delete(insertion.pos, insertion.pos + node.nodeSize);
            return true;
          })
          .insertFileEmbedGroup(insertion)
          .run();
        // ProseMirror applies this drag again from its dragstart coordinates, against the
        // document the commands above just changed, which can delete the row that shifted into
        // the dragged node's old position. The drop is handled here.
        event.preventDefault();
        event.stopPropagation();
      }}
      className={cx({ "relative rounded-sm border border-dashed border-accent": isDropZone })}
      contentEditable={false}
    >
      <NodeActionsWrapper selected={selected} asChild>
        <Row
          className={cx("embed", { [connectedFileRowClassName(isLastInGroup)]: isConnectedRow })}
          role={isInGroup ? "treeitem" : undefined}
        >
          {hasPreview ? (
            <RowDetails asChild>
              {isThumbnailLoading ? (
                <figure className="preview" style={frameStyle}>
                  <div style={{ position: "absolute", top: "50%", left: "50%", transform: "translate(-50%, -50%)" }}>
                    <LoadingSpinner className="size-16" />
                  </div>
                </figure>
              ) : file.thumbnail ? (
                showingVideoPlayer ? (
                  <div className="preview" style={frameStyle}>
                    <div id={`${uid}-video`}></div>
                  </div>
                ) : (
                  <figure className="preview" style={frameStyle}>
                    <img
                      src={file.thumbnail.url}
                      style={{
                        position: "absolute",
                        height: "100%",
                        // Constrain the still in both axes and show the whole
                        // frame once the box matches the video's own ratio;
                        // "cover" would crop the top and bottom off a portrait
                        // still. Files with unknown dimensions keep the 16:9 box,
                        // where cropping to fill still looks better than bars.
                        width: "100%",
                        objectFit: videoFrameIsPortrait(file) ? "contain" : "cover",
                        borderRadius: "var(--border-radius-1) var(--border-radius-1) 0 0",
                      }}
                    />
                    <LinkButton
                      style={{
                        position: "absolute",
                        top: "50%",
                        left: "50%",
                        transform: "translate(-50%, -50%)",
                      }}
                      onClick={() => setShowingVideoPlayer(true)}
                      aria-label="Watch"
                    >
                      <PlayVideoIcon />
                    </LinkButton>
                    <div style={{ position: "absolute", top: "var(--spacer-5)", right: "var(--spacer-5)" }}>
                      <WithTooltip tip="Replace thumbnail">
                        <label
                          className={buttonVariants({ size: "default", color: "primary" })}
                          aria-label="Replace thumbnail"
                        >
                          {thumbnailInput}
                          <ArrowUp pack="filled" className="size-5" />
                        </label>
                      </WithTooltip>
                    </div>
                  </figure>
                )
              ) : (
                <div className="preview" style={frameStyle}>
                  <Placeholder>
                    <label className={buttonVariants({ size: "default", color: "primary" })}>
                      {thumbnailInput}
                      <ArrowUp pack="filled" className="size-5" />
                      Upload a thumbnail
                    </label>
                    <div>
                      The thumbnail image is shown as a preview in the embedded video player. Your image should have a
                      16:9 aspect ratio, at least 1280x720px, and be in JPG, PNG, or GIF format.
                    </div>
                    <Separator>or</Separator>
                    <div>
                      <Button onClick={generateThumbnail}>Generate a thumbnail</Button>
                    </div>
                  </Placeholder>
                </div>
              )}
            </RowDetails>
          ) : null}
          <NodeActionsMenu
            editor={editor}
            getPos={getPos}
            actions={!isInGroup || fileEmbedGroups.length > 0 || parentNode.childCount > 1 ? [folderAction] : []}
            // On phones, stays on the line of the file's buttons: at the end of the row it covers the open drawer.
            className={hasPreview ? "max-sm:bottom-0 max-sm:row-[3/4]" : "max-sm:bottom-0 max-sm:row-[2/3]"}
          />
          <RowContent className="content">
            {!isFailedUpload && file.is_streamable && node.attrs.collapsed ? (
              <label className="thumbnail" aria-label="Upload a thumbnail">
                {isThumbnailLoading ? (
                  <div style={{ placeSelf: "center" }}>
                    <LoadingSpinner className="size-12" />
                  </div>
                ) : (
                  <>
                    {file.thumbnail ? <img src={file.thumbnail.url} /> : null}
                    <Placeholder>
                      {thumbnailInput}
                      <ArrowUp pack="filled" className="size-5" />
                    </Placeholder>
                  </>
                )}
              </label>
            ) : null}
            <FileRowContent
              extension={file.extension}
              name={file.display_name}
              externalLinkUrl={file.url}
              isUploading={!isComplete}
              hideIcon={file.is_streamable ? !isFailedUpload : false}
              thumbnailUrl={imageThumbnailUrl}
              details={
                <>
                  {/* A promoted web build's zip is not a hand-uploaded file: label it so the seller
                      knows which row the deploy pipeline owns. */}
                  {file.web_build ? (
                    <li>
                      <Pill size="small">Web app, version {file.web_build.number}</Pill>
                    </li>
                  ) : null}
                  {file.web_build?.status === "live" ? <li>Added {deployedAgo(file.web_build.deployed_at)}</li> : null}

                  {file.extension ? <li>{file.extension}</li> : null}

                  {isFailedUpload ? (
                    <li className="text-danger-text">Upload failed</li>
                  ) : file.extension === "URL" ? (
                    <li>{file.url}</li>
                  ) : uploadProgress != null ? (
                    <li>
                      {summarizeUploadProgress(uploadProgress.percent, uploadProgress.bitrate, file.file_size ?? 0)}
                    </li>
                  ) : file.file_size != null ? (
                    <li>{FileUtils.getFullFileSizeString(file.file_size)}</li>
                  ) : null}

                  {file.is_streamable && isComplete && !isFailedUpload ? (
                    <li>
                      <LinkButton onClick={() => setExpanded(!expanded)}>
                        {file.subtitle_files.length}{" "}
                        {file.subtitle_files.length === 1 ? "closed caption" : "closed captions"}
                      </LinkButton>
                    </li>
                  ) : null}

                  {isComplete && file.is_transcoding_in_progress ? <li>Transcoding in progress</li> : null}
                </>
              }
            />
          </RowContent>

          {/* Leaves room for the mobile actions button, which NodeActionsMenu pins to the left of this line. */}
          <RowActions className="max-sm:pl-12">
            {file.web_build?.version_history ? <VersionHistoryButton /> : null}
            {viewUrl && !isFailedUpload ? (
              <NavigationButton href={viewUrl} target="_blank" rel="noopener noreferrer">
                View
              </NavigationButton>
            ) : null}
            {downloadUrl && !file.stream_only && !isFailedUpload ? (
              <NavigationButton
                href={downloadUrl}
                download={`${file.display_name}.${file.extension?.toLocaleLowerCase()}`}
              >
                Download
              </NavigationButton>
            ) : null}

            {!isFailedUpload && file.is_streamable ? (
              <Popover>
                <PopoverAnchor>
                  <PopoverTrigger aria-label="Thumbnail view" asChild>
                    <Button size="icon">
                      {node.attrs.collapsed ? <Fullscreen className="size-5" /> : <FullscreenExit className="size-5" />}
                    </Button>
                  </PopoverTrigger>
                </PopoverAnchor>
                <PopoverContent sideOffset={4} className="border-0 p-0 shadow-none">
                  <Menu>
                    <PopoverClose asChild>
                      <MenuItem
                        onClick={() => {
                          updateAttributes({ collapsed: !node.attrs.collapsed });
                        }}
                      >
                        {node.attrs.collapsed ? (
                          <Fullscreen className="size-5" />
                        ) : (
                          <FullscreenExit className="size-5" />
                        )}
                        <span>{node.attrs.collapsed ? "Expand selected" : "Collapse selected"}</span>
                      </MenuItem>
                    </PopoverClose>
                    <PopoverClose asChild>
                      <MenuItem
                        onClick={() => {
                          editor.commands.command(({ tr }) => {
                            const targetState = !node.attrs.collapsed;
                            tr.doc.descendants((node, pos) => {
                              if (node.type.name === FileEmbed.name && node.attrs.collapsed !== targetState) {
                                tr.setNodeMarkup(pos, null, {
                                  ...node.attrs,
                                  collapsed: targetState,
                                });
                              }
                            });
                            return true;
                          });
                        }}
                      >
                        {node.attrs.collapsed ? (
                          <Fullscreen className="size-5" />
                        ) : (
                          <FullscreenExit className="size-5" />
                        )}
                        <span>{node.attrs.collapsed ? "Expand all thumbnails" : "Collapse all thumbnails"}</span>
                      </MenuItem>
                    </PopoverClose>
                  </Menu>
                </PopoverContent>
              </Popover>
            ) : null}

            {!isFailedUpload && (!file.is_streamable || isComplete) ? (
              <Button
                size="icon"
                onClick={() => setExpanded(!expanded)}
                aria-label={expanded ? "Close drawer" : "Edit"}
              >
                {expanded ? <ChevronUp className="size-5" /> : <ChevronDown className="size-5" />}
              </Button>
            ) : null}

            {!isComplete ? (
              <Button color="danger" outline onClick={onCancel} aria-label="Cancel">
                Cancel
              </Button>
            ) : null}

            {isFailedUpload ? (
              <>
                {/* Keyed per attempt so a re-pick of the same file still fires change; resetting
                    the value instead can revoke a handle Evaporate is still reading. */}
                <input
                  ref={retryInputRef}
                  key={localFileUrl}
                  type="file"
                  hidden
                  onChange={(event) => {
                    const picked = event.target.files?.[0];
                    if (picked) config?.onRetryUpload?.(file.id, event.target);
                  }}
                />
                <Button color="primary" onClick={() => retryInputRef.current?.click()}>
                  Upload again
                </Button>
                <Button color="danger" outline onClick={onCancel} aria-label="Remove">
                  Remove
                </Button>
              </>
            ) : null}

            {!isFailedUpload && FileUtils.isAudioExtension(file.extension) ? (
              <Button color="primary" onClick={() => setShowingAudioDrawer(!showingAudioDrawer)}>
                {showingAudioDrawer ? "Close" : "Play"}
              </Button>
            ) : null}

            {!isFailedUpload && file.is_streamable && node.attrs.collapsed ? (
              <Button
                color={showingVideoPlayer ? undefined : "primary"}
                onClick={() => setShowingVideoPlayer(!showingVideoPlayer)}
              >
                {showingVideoPlayer ? "Close" : "Play"}
              </Button>
            ) : null}
          </RowActions>

          {file.description?.trim() && !expanded ? (
            <RowDetails>
              <p className="ml-2 whitespace-pre-wrap">{file.description}</p>
            </RowDetails>
          ) : null}

          {showingAudioDrawer && downloadUrl ? (
            <RowDetails>
              <AudioPlayer src={downloadUrl} />
            </RowDetails>
          ) : null}

          {expanded && !isFailedUpload ? (
            <RowDetails className="drawer flex flex-col gap-4">
              <Fieldset>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}name`}>Name</Label>
                </FieldsetTitle>
                <Input
                  type="text"
                  id={`${uid}name`}
                  value={file.display_name}
                  onChange={(evt) => updateFile({ display_name: evt.target.value })}
                />
              </Fieldset>

              <Fieldset>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}description`}>Description</Label>
                </FieldsetTitle>
                <Textarea
                  id={`${uid}description`}
                  rows={3}
                  maxLength={65_535}
                  value={file.description ?? ""}
                  onChange={(evt) => updateFile({ description: evt.target.value })}
                />
              </Fieldset>

              {FileUtils.isDocumentExtension(file.extension) ? (
                <Fieldset>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}isbn`}>ISBN</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}isbn`}
                    value={file.isbn ?? ""}
                    onChange={(evt) => updateFile({ isbn: evt.target.value })}
                  />
                </Fieldset>
              ) : null}

              {file.is_pdf ? (
                <Switch
                  checked={file.pdf_stamp_enabled}
                  onChange={(e) => updateFile({ pdf_stamp_enabled: e.target.checked, pdf_stamp_changed: true })}
                  label={
                    <>
                      Stamp this PDF with buyer information{" "}
                      <a href="/help/article/130-pdf-stamping" target="_blank" rel="noreferrer">
                        Learn more
                      </a>
                    </>
                  }
                />
              ) : null}

              {pdfReaderControlsEnabled && file.is_pdf && file.stream_only ? (
                <>
                  <Fieldset>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}copy_word_limit`}>Words buyers can copy at a time</Label>
                    </FieldsetTitle>
                    <Input
                      type="number"
                      min={1}
                      max={100000}
                      step={1}
                      placeholder="No limit"
                      id={`${uid}copy_word_limit`}
                      value={file.copy_word_limit ?? ""}
                      onChange={(evt) =>
                        updateFile({ copy_word_limit: evt.target.value === "" ? null : Number(evt.target.value) })
                      }
                    />
                  </Fieldset>
                  <Fieldset>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}print_limit`}>Printing</Label>
                    </FieldsetTitle>
                    <Select
                      id={`${uid}print_limit`}
                      value={file.print_limit ?? ""}
                      onChange={(evt) => {
                        const { value } = evt.target;
                        updateFile({ print_limit: value === "current_page" || value === "none" ? value : null });
                      }}
                    >
                      <option value="">No limit</option>
                      <option value="current_page">One page at a time</option>
                      <option value="none">Off</option>
                    </Select>
                    <FieldsetDescription>
                      Copy and print limits apply when buyers read in their browser. Buyers can still take screenshots.
                    </FieldsetDescription>
                  </Fieldset>
                </>
              ) : null}

              {(file.is_pdf || file.extension === "EPUB") && (!file.stream_only || canSendToKindle) ? (
                <Switch
                  checked={!file.hide_kindle_and_read_buttons}
                  onChange={(e) => updateFile({ hide_kindle_and_read_buttons: !e.target.checked })}
                  label={
                    // With downloads disabled, buyers always keep Read: it is their only way to open the file.
                    file.stream_only
                      ? 'Show "Send to Kindle" button on the download page'
                      : 'Show "Send to Kindle" and "Read" buttons on the download page'
                  }
                />
              ) : null}

              {file.is_streamable ? (
                <Fieldset>
                  <FieldsetTitle>Subtitles</FieldsetTitle>
                  <div className="flex flex-col gap-4">
                    <SubtitleList
                      subtitleFiles={file.subtitle_files}
                      onRemoveSubtitle={removeSubtitle}
                      onCancelSubtitleUpload={removeSubtitle}
                      onChangeSubtitleLanguage={(url, language) =>
                        updateFile({
                          subtitle_files: file.subtitle_files.map((subtitle) =>
                            subtitle.url === url ? { ...subtitle, language } : subtitle,
                          ),
                        })
                      }
                    />
                    <SubtitleUploadBox onUploadFiles={uploadSubtitles} />
                  </div>
                </Fieldset>
              ) : null}

              {downloadsUnavailableForDocument ? (
                // The explanation is the point of showing this switch, so dim the control only:
                // Switch fades its whole label wrapper, which would hide the reason at 0.3 opacity.
                <div className="flex flex-col">
                  <div className="flex items-center gap-2">
                    <Switch
                      checked={file.stream_only}
                      disabled
                      onChange={(e) => updateFile({ stream_only: e.target.checked })}
                      aria-label="Disable file downloads"
                      aria-describedby={`${uid}downloads-disabled`}
                    />
                    <span>Disable file downloads</span>
                  </div>
                  <small id={`${uid}downloads-disabled`} className="block text-muted">
                    This file is too large for the in-browser reader, so downloads can&apos;t be turned off
                  </small>
                </div>
              ) : canDisableDownloads ? (
                <Switch
                  checked={file.stream_only}
                  onChange={(e) => updateFile({ stream_only: e.target.checked })}
                  label={
                    file.is_streamable ? (
                      <>
                        Disable file downloads (stream only){" "}
                        <a href="/help/article/43-streaming-videos" target="_blank" rel="noreferrer">
                          Learn more
                        </a>
                      </>
                    ) : (
                      "Disable file downloads (buyers read it in the browser instead)"
                    )
                  }
                />
              ) : null}
            </RowDetails>
          ) : null}
        </Row>
      </NodeActionsWrapper>
      {isDropZone ? (
        <div className="absolute inset-0 bg-backdrop">
          <div
            className={`${buttonVariants({ size: "default", color: "primary" })} absolute top-1/2 left-1/2 -translate-1/2`}
          >
            Create folder with 2 items
          </div>
        </div>
      ) : null}
    </NodeViewWrapper>
  );
};

export type FileEmbedConfig = {
  filesById: Map<string, FileEntry>;
  // Cancelling releases Evaporate's hold on the picked File; the content tab uses this
  // to know when the toolbar file input can be reset.
  onUploadCancelled?: (fileId: string) => void;
  // Takes the input, not the File: an over-budget pick must keep its input alive (see snapshotPickedFiles).
  onRetryUpload?: (fileId: string, input: HTMLInputElement) => void;
};

export const FileEmbed = TiptapNode.create<{ getConfig?: () => FileEmbedConfig }>({
  name: "fileEmbed",
  group: "block",
  marks: "",
  atom: true,
  selectable: true,
  draggable: true,

  addAttributes: () => ({
    // Tiptap's default parser turns a digits-only string into a number, and an upload's temporary hex id can be all digits.
    id: { parseHTML: (element) => element.getAttribute("id") },
    uid: {},
    url: { default: undefined },
    collapsed: { default: false },
  }),
  parseHTML: () => [{ tag: "file-embed" }],
  renderHTML: ({ HTMLAttributes }) => ["file-embed", HTMLAttributes],

  addNodeView() {
    return ReactNodeViewRenderer((props: NodeViewProps) =>
      FileEmbedNodeView({ ...props, config: this.options.getConfig?.() }),
    );
  },

  addProseMirrorPlugins() {
    const config = this.options.getConfig?.();
    if (!config) return [];
    const editor = this.editor;

    return [
      new Plugin({
        props: {
          transformCopied(slice) {
            const fragment = DOMSerializer.fromSchema(editor.schema).serializeFragment(slice.content);
            fragment.querySelectorAll("file-embed").forEach((node) => {
              const id = node.getAttribute("id");
              if (id) {
                const file = config.filesById.get(id);
                if (file?.url) node.setAttribute("url", file.url);
              }
            });

            return ProseMirrorDOMParser.fromSchema(editor.schema).parseSlice(fragment);
          },
        },
      }),
    ];
  },
});
