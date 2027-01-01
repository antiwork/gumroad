import { Image as ImageIcon } from "@boxicons/react";
import { Node as TiptapNode } from "@tiptap/core";
import { Node as ProseMirrorNode } from "@tiptap/pm/model";
import { TextSelection, Transaction } from "@tiptap/pm/state";
import { insertPoint } from "@tiptap/pm/transform";
import { EditorView } from "@tiptap/pm/view";
import { NodeViewContent, NodeViewProps, NodeViewWrapper, ReactNodeViewRenderer } from "@tiptap/react";
import * as React from "react";

import { assertDefined } from "$app/utils/assert";
import { classNames } from "$app/utils/classNames";
import FileUtils from "$app/utils/file";
import { assertString } from "$app/utils/guards";
import { isLikelyImageFile, prepareImageForUpload, heicDecodingLikely } from "$app/utils/prepareImageForUpload";
import {
  canResetFileInputAfterSnapshot,
  fileListMatchesPickedFiles,
  snapshotPickedFiles,
} from "$app/utils/snapshotPickedFile";

import { LoadingSpinner } from "$app/components/LoadingSpinner";
import {
  getInsertAtFromSelection,
  ImageUploadSettings,
  MenuItem,
  useImageUploadSettings,
} from "$app/components/RichTextEditor";
import { showAlert } from "$app/components/server-components/Alert";
import { useOnOutsideClick } from "$app/components/useOnOutsideClick";

const forEachImage = (
  view: EditorView,
  src: string,
  cb: (descendant: ProseMirrorNode, nodePos: number) => void,
): void =>
  view.state.doc.descendants((descendant, nodePos) => {
    if (descendant.type.name === "image" && descendant.attrs.src === src) cb(descendant, nodePos);
  });

// Keeps the other attributes: a link can be added while the upload is still running.
const setImageSrcInView = (view: EditorView, src: string, newSrc: string) =>
  forEachImage(view, src, (descendant, nodePos) => {
    view.dispatch(
      view.state.tr.setNodeMarkup(nodePos, undefined, { ...descendant.attrs, src: newSrc, uploading: undefined }),
    );
  });

const deleteImageInView = (view: EditorView, src: string) =>
  forEachImage(view, src, (descendant, nodePos) => {
    view.dispatch(view.state.tr.deleteRange(nodePos, nodePos + descendant.nodeSize));
  });

// Object URLs created here for uploads that have not settled yet. A section saved during a failed
// upload can reload holding a dead blob: src from an earlier session; only URLs recorded here are
// in flight, so ProfileSectionsForm can tell the two apart instead of blocking edits forever.
const pendingUploadUrls = new Set<string>();
export const isPendingUploadUrl = (src: string): boolean => pendingUploadUrls.has(src);

// Keep insertAt valid while decode/resize runs. Callers may already map through
// file snapshotting; this covers the slower prepareImageForUpload window.
// One shared dispatch hook per view: overlapping uploadImages must not restore
// a captured handler and rip out a still-running tracker.
type PosMapper = (tr: Transaction) => void;
type DispatchHook = { original: EditorView["dispatch"]; mappers: Set<PosMapper> };
const dispatchHooks = new WeakMap<EditorView, DispatchHook>();

const trackMappedPos = (view: EditorView, start: number) => {
  let pos = start;
  const mapper: PosMapper = (tr) => {
    pos = tr.mapping.map(pos);
  };

  let hook = dispatchHooks.get(view);
  if (!hook) {
    const original = view.dispatch.bind(view);
    const mappers = new Set<PosMapper>();
    view.dispatch = (tr: Transaction) => {
      if (tr.docChanged) {
        for (const map of mappers) map(tr);
      }
      original(tr);
    };
    hook = { original, mappers };
    dispatchHooks.set(view, hook);
  }
  hook.mappers.add(mapper);

  return {
    get: () => pos,
    stop: () => {
      const current = dispatchHooks.get(view);
      if (!current) return;
      current.mappers.delete(mapper);
      if (current.mappers.size === 0) {
        view.dispatch = current.original;
        dispatchHooks.delete(view);
      }
    },
  };
};

export const IMAGE_GALLERY_NAME = "imageGallery";
export const MAX_GALLERY_IMAGES = 9;

// The gallery around `pos`, with the nearest position between two of its images.
const findGalleryAt = (doc: ProseMirrorNode, pos: number) => {
  const $pos = doc.resolve(pos);
  for (let depth = $pos.depth; depth > 0; depth--) {
    const node = $pos.node(depth);
    if (node.type.name !== IMAGE_GALLERY_NAME) continue;
    return {
      insertAt: $pos.depth > depth ? $pos.after(depth + 1) : pos,
      end: $pos.end(depth),
      room: MAX_GALLERY_IMAGES - node.childCount,
    };
  }
  return null;
};

export const imageInputAccept = (imageSettings: ImageUploadSettings) =>
  [
    ...imageSettings.allowedExtensions.map((ext) => `.${ext}`),
    "image/avif",
    ...(heicDecodingLikely() ? [".heic", ".heif"] : []),
  ].join(",");

export const uploadImages = ({
  view,
  files,
  imageSettings,
  insertAt = getInsertAtFromSelection(view.state.selection),
  asGallery = false,
}: {
  view: EditorView;
  files: File[];
  insertAt?: number | undefined;
  imageSettings: ImageUploadSettings | null;
  // Adds the images to the gallery at `insertAt`, or wraps them in a new one.
  asGallery?: boolean;
}) => {
  if (!imageSettings || !files.length) return Promise.resolve();

  const { maxFileSize } = imageSettings;

  return (async () => {
    const mapped = trackMappedPos(view, insertAt);
    const prepared: File[] = [];
    try {
      for (const file of files) {
        try {
          const next = isLikelyImageFile(file)
            ? await prepareImageForUpload(file, maxFileSize ? { maxBytes: maxFileSize } : undefined)
            : file;
          // Check the post-prep name so HEIC/AVIF that re-encoded to JPEG pass, while
          // SVG/ICO that skipped prep still fail the editor's extension allow-list.
          if (!FileUtils.isFileNameExtensionAllowed(next.name, imageSettings.allowedExtensions)) {
            showAlert("Invalid file type.", "error");
            continue;
          }
          if (maxFileSize && next.size > maxFileSize) {
            showAlert(`File is too large (max allowed size is ${FileUtils.getReadableFileSize(maxFileSize)})`, "error");
            continue;
          }
          prepared.push(next);
        } catch {
          showAlert("Could not process that image.", "error");
        }
      }
      if (!prepared.length) return;

      const imageSchema = assertDefined(view.state.schema.nodes.image, "Image node type missing");
      const gallery = findGalleryAt(view.state.doc, mapped.get());
      const pos = gallery ? (asGallery ? gallery.end : gallery.insertAt) : mapped.get();
      const room = gallery ? gallery.room : asGallery ? MAX_GALLERY_IMAGES : Infinity;
      if (prepared.length > room) {
        showAlert(`A gallery can hold up to ${MAX_GALLERY_IMAGES} images.`, "error");
        prepared.length = room;
        if (!room) return;
      }

      // We reverse the files so their order in the editor is the same as the order they were selected
      const filesWithUrls = [...prepared].reverse().map((file) => {
        const src = URL.createObjectURL(file);
        pendingUploadUrls.add(src);
        return { file, src, node: imageSchema.create({ src, uploading: true }) };
      });
      if (asGallery && !gallery) {
        const gallerySchema = assertDefined(view.state.schema.nodes[IMAGE_GALLERY_NAME], "Gallery node type missing");
        const images = filesWithUrls.map(({ node }) => node).reverse();
        view.dispatch(view.state.tr.insert(pos, gallerySchema.create(null, images)));
      } else {
        for (const { node } of filesWithUrls) view.dispatch(view.state.tr.insert(pos, node));
      }

      await Promise.all(
        filesWithUrls.map(
          ({ file, src }) =>
            imageSettings.onUpload(file, src)?.then(
              (newSrc) => {
                pendingUploadUrls.delete(src);
                setImageSrcInView(view, src, newSrc);
              },
              () => {
                pendingUploadUrls.delete(src);
                deleteImageInView(view, src);
              },
            ) ?? Promise.resolve(),
        ),
      );
    } finally {
      mapped.stop();
    }
  })();
};

const ImageNodeView = ({ node, editor, getPos }: NodeViewProps) => {
  const [hasFocus, setHasFocus] = React.useState(false);
  const nodeRef = React.useRef(null);

  const { attrs } = node;

  const handleImageClick = React.useCallback(() => {
    if (editor.isEditable) {
      setHasFocus(true);
      editor.commands.setNodeSelection(getPos());
    }
  }, [editor, getPos]);

  useOnOutsideClick([nodeRef], () => setHasFocus(false));

  const [isImageLoaded, setIsImageLoaded] = React.useState(false);
  const isUploading = editor.isEditable && !!attrs.uploading && isImageLoaded;
  const imageMarkup = (
    <img
      {...{ ...attrs, uploading: undefined }}
      className={classNames(
        "selection:bg-muted",
        editor.isEditable && "cursor-pointer",
        hasFocus && "outline-2 outline-accent",
      )}
      onLoad={() => setIsImageLoaded(true)}
      onClick={handleImageClick}
      data-drag-handle
      contentEditable={false}
    />
  );

  return (
    <NodeViewWrapper>
      <figure ref={nodeRef} style={isUploading ? { position: "relative" } : undefined}>
        {attrs.link ? (
          <a href={assertString(attrs.link)} target="_blank" rel="noopener noreferrer nofollow">
            {imageMarkup}
          </a>
        ) : (
          imageMarkup
        )}
        {/* Always in the page, with no height while it is empty and closed. ProseMirror can put the caret here
            at any time, and without this element the browser writes the typed text outside the document. */}
        <NodeViewContent
          as="p"
          className={
            hasFocus || node.content.size > 0
              ? classNames("figcaption", !node.content.size && "is-empty")
              : "pointer-events-none m-0! h-0"
          }
          data-placeholder="Add a caption"
        />

        {isUploading ? (
          <div
            style={{
              position: "absolute",
              top: 0,
              left: 0,
              background: "rgb(var(--color) / var(--gray-3))",
              width: "100%",
              height: "100%",
            }}
          >
            <div
              style={{
                position: "absolute",
                top: "50%",
                left: "50%",
                transform: "translate(-50%, -50%)",
              }}
            >
              <LoadingSpinner className="size-16" />
            </div>
          </div>
        ) : null}
      </figure>
    </NodeViewWrapper>
  );
};

export const Image = TiptapNode.create({
  name: "image",
  inline: false,
  group: "block",
  content: "inline*",
  draggable: true,
  // fixes bug, see: https://github.com/gumroad/web/pull/24134#issuecomment-1247356616
  isolating: true,
  addAttributes: () => ({
    src: { default: null },
    alt: { default: null },
    link: { default: null },
    uploading: { default: undefined },
  }),
  parseHTML: () => [
    {
      tag: "figure",
      getAttrs: (node) => {
        if (!(node instanceof Node)) return false;
        const childNode = node.childNodes[0];
        if (childNode instanceof HTMLAnchorElement) {
          const img = childNode.childNodes[0];
          if (!(img instanceof HTMLImageElement)) return false;
          return { src: img.src, alt: img.getAttribute("alt"), link: childNode.href };
        } else if (childNode instanceof HTMLImageElement) {
          return { src: childNode.src, alt: childNode.getAttribute("alt") };
        }

        return false;
      },
      contentElement: (node) => {
        const captionNode = node.childNodes[1];
        if (!(captionNode instanceof HTMLParagraphElement && captionNode.classList.contains("figcaption")))
          return document.createElement("p");

        return captionNode;
      },
    },
  ],
  renderHTML: ({ HTMLAttributes }) => {
    if (typeof HTMLAttributes.link === "string") {
      return [
        "figure",
        [
          "a",
          {
            href: HTMLAttributes.link,
            target: "_blank",
            rel: "noopener noreferrer nofollow",
          },
          ["img", HTMLAttributes],
        ],
        ["p", { class: "figcaption" }, 0],
      ];
    }
    return ["figure", ["img", HTMLAttributes], ["p", { class: "figcaption" }, 0]];
  },

  addNodeView() {
    return ReactNodeViewRenderer(ImageNodeView);
  },

  addKeyboardShortcuts() {
    return {
      // ProseMirror never splits an isolating node, so without this Enter does nothing in a caption.
      Enter: ({ editor }) => {
        const { $from, $to } = editor.state.selection;
        const { paragraph } = editor.schema.nodes;
        if ($from.parent.type !== this.type || !$from.sameParent($to) || !paragraph) return false;
        const below = insertPoint(editor.state.doc, $from.after(), paragraph);
        if (below === null) return false;
        const { tr } = editor.state;
        tr.insert(below, paragraph.create(null, $from.parent.content.cut($to.parentOffset)))
          .setSelection(TextSelection.create(tr.doc, below + 1))
          .delete($from.pos, $from.end());
        editor.view.dispatch(tr.scrollIntoView());
        return true;
      },
    };
  },

  menuItem: (editor) => {
    const inputRef = React.useRef<HTMLInputElement | null>(null);
    const snapshotInFlight = React.useRef(false);
    const imageSettings = useImageUploadSettings();
    if (!imageSettings) return null;
    return (
      <>
        <MenuItem
          name="Insert image"
          icon={<ImageIcon className="size-5" />}
          active={editor.isActive("image")}
          onClick={() => {
            if (snapshotInFlight.current || inputRef.current?.disabled) return;
            inputRef.current?.click();
          }}
        />
        <input
          className="sr-only"
          ref={inputRef}
          multiple
          type="file"
          accept={imageInputAccept(imageSettings)}
          onChange={(e) => {
            const input = e.target;
            if (snapshotInFlight.current || !input.files) return;
            const picked = [...input.files];
            if (!picked.length) return;
            // Map the caret through edits that land while we read the file.
            let insertAt = getInsertAtFromSelection(editor.view.state.selection);
            const mapInsertAt = ({ transaction }: { transaction: { mapping: { map: (pos: number) => number } } }) => {
              insertAt = transaction.mapping.map(insertAt);
            };
            editor.on("transaction", mapInsertAt);
            snapshotInFlight.current = true;
            input.disabled = true;
            void snapshotPickedFiles(picked)
              .then(async (files) => {
                const uploads = uploadImages({ view: editor.view, files, imageSettings, insertAt });
                const snapshotted =
                  fileListMatchesPickedFiles(input.files, picked) && canResetFileInputAfterSnapshot(picked, files);
                if (snapshotted) input.value = "";
                if (!snapshotted) {
                  await uploads;
                  if (fileListMatchesPickedFiles(input.files, picked)) input.value = "";
                }
              })
              .catch((error: unknown) => {
                showAlert(error instanceof Error ? error.message : "Could not read the selected file.", "error");
                if (fileListMatchesPickedFiles(input.files, picked)) input.value = "";
              })
              .finally(() => {
                editor.off("transaction", mapInsertAt);
                snapshotInFlight.current = false;
                input.disabled = false;
              });
          }}
        />
      </>
    );
  },
});
