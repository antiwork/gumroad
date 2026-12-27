import { Check, ChevronDown, ChevronRight, Cog, Dropbox as DropboxIcon, Folder, Pencil } from "@boxicons/react";
import { Node as TiptapNode } from "@tiptap/core";
import { Fragment, Node as ProseMirrorNode, Slice } from "@tiptap/pm/model";
import { Plugin } from "@tiptap/pm/state";
import { NodeViewContent, NodeViewProps, NodeViewWrapper, ReactNodeViewRenderer } from "@tiptap/react";
import * as React from "react";

import {
  folderArchiveFailedMessage,
  getFolderArchiveDownloadUrl,
  getProductFileDownloadInfos,
} from "$app/data/products";
import { isTuple } from "$app/utils/array";
import { classNames } from "$app/utils/classNames";
import { assertString } from "$app/utils/guards";
import GuidGenerator from "$app/utils/guid_generator";
import { assertResponseError } from "$app/utils/request";

import { Button, NavigationButton } from "$app/components/Button";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { Popover, PopoverAnchor, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { endOfNodeWithUid, selectionAfterInsertedNode } from "$app/components/RichTextEditor";
import { showAlert } from "$app/components/server-components/Alert";
import { NodeActionsMenu, NodeActionsWrapper } from "$app/components/TiptapExtensions/NodeActionsMenu";
import { Input } from "$app/components/ui/Input";
import { MenuItem } from "$app/components/ui/Menu";
import { Row, RowActions, RowContent, RowDetails, Rows } from "$app/components/ui/Rows";
import { Switch } from "$app/components/ui/Switch";
import { useRunOnce } from "$app/components/useRunOnce";

type FileEntry = {
  id: string;
  display_name: string;
  url: string | null;
  stream_only: boolean;
  pdf_stamp_enabled: boolean;
  is_streamable: boolean;
  file_size: number | null;
};
type FileGroupConfig = {
  productId: string;
  variantId: string | null;
  // Result intentionally ignored — awaited only for completion, so any async fn fits.
  prepareDownload: () => Promise<unknown>;
  filesById: Map<string, FileEntry>;
};
type FileEmbedGroupStorage = { lastCreatedUid: string | null };

export const titleWithFallback = (title: unknown) => (title ? String(title).trim() : "") || "Untitled";

export const useFilesInGroup = (node: ProseMirrorNode | null, filesById: Map<string, FileEntry>) =>
  React.useMemo(() => {
    if (!node) return { files: [], hasStreamable: false };
    const filesInGroup: FileEntry[] = [];
    node.content.forEach((c) => {
      if (typeof c.attrs.id !== "string") return;
      const file = filesById.get(c.attrs.id);
      if (file) filesInGroup.push(file);
    });
    return { files: filesInGroup, hasStreamable: filesInGroup.some((file) => file.is_streamable) };
  }, [node, filesById]);

// The actual archive size limit is 500 MB (524288000B)
const ARCHIVE_SIZE_LIMIT_IN_BYTES = 500000000;
const FileEmbedGroupNodeView = ({
  editor,
  node,
  updateAttributes,
  config,
  extension,
  selected,
  getPos,
}: NodeViewProps & { config: FileGroupConfig }) => {
  const [expanded, setExpanded] = React.useState(false);
  const [downloading, setDownloading] = React.useState(false);
  const [editing, setEditing] = React.useState(false);
  // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- https://tiptap.dev/guide/typescript#storage-types
  const storage = extension.storage as FileEmbedGroupStorage;
  const isNew = node.attrs.uid === storage.lastCreatedUid;
  const { files, hasStreamable } = useFilesInGroup(node, config.filesById);
  const downloadableFiles = files.filter((file) => !!file.url && !file.stream_only);

  const folderTitle = titleWithFallback(node.attrs.name);
  const showDownloadButton =
    downloadableFiles.length > 0 &&
    !downloadableFiles.some((file) => file.pdf_stamp_enabled) &&
    downloadableFiles.reduce((total, file) => total + (file.file_size ?? 0), 0) < ARCHIVE_SIZE_LIMIT_IN_BYTES;
  const folderId = assertString(node.attrs.uid);

  const inputRef = React.useRef<HTMLInputElement>(null);
  useRunOnce(() => {
    if (isNew) {
      setExpanded(true);
      setEditing(true);
      storage.lastCreatedUid = null;
      // This causes a React error if called without a timeout
      setTimeout(() => inputRef.current?.focus(), 0);
    }
  });
  const uid = React.useId();
  const updateName = (name: string) => {
    updateAttributes({ ...node.attrs, name });
    setEditing(false);
  };

  const downloadArchive = async () => {
    try {
      const archive = await getFolderArchiveDownloadUrl(
        Routes.download_folder_archive_path(folderId, {
          product_id: config.productId,
          variant_id: config.variantId,
        }),
      );
      if (archive.url) {
        window.location.href = archive.url;
        setDownloading(false);
      } else if (archive.status === "failed") {
        showAlert(folderArchiveFailedMessage(archive), "error");
        setDownloading(false);
      } else setTimeout(() => void downloadArchive(), 5000);
    } catch (e) {
      assertResponseError(e);
      showAlert(e.message, "error");
      setDownloading(false);
    }
  };

  const download = async () => {
    setDownloading(true);
    await config.prepareDownload();
    await downloadArchive();
  };

  const saveToDropbox = async () => {
    setDownloading(true);
    try {
      await config.prepareDownload();
      const fileDownloadInfos = await getProductFileDownloadInfos(
        Routes.download_product_files_path(config.productId, {
          product_file_ids: downloadableFiles.map((file) => file.id),
        }),
      );
      if (fileDownloadInfos.length > 0) Dropbox.save({ files: fileDownloadInfos });
    } catch (e) {
      assertResponseError(e);
      showAlert(e.message, "error");
    }
    setDownloading(false);
  };

  return (
    <NodeViewWrapper contentEditable={false}>
      <Rows
        role="tree"
        onDragOver={() => {
          if (!expanded && editor.view.dragging?.slice.content.firstChild?.type.name === "fileEmbed") {
            setExpanded(true);
          }
        }}
      >
        <NodeActionsWrapper selected={selected} isEditable={editor.isEditable} asChild>
          <Row role="treeitem" aria-expanded={expanded}>
            {editor.isEditable ? (
              <NodeActionsMenu
                editor={editor}
                getPos={getPos}
                actions={[
                  {
                    item: () => (
                      <>
                        <Cog className="size-5" />
                        <span>Settings</span>
                      </>
                    ),
                    menu: () => (
                      <MenuItem asChild>
                        <div>
                          <Switch
                            checked={node.attrs.expandedByDefault === true}
                            onChange={(e) => updateAttributes({ ...node.attrs, expandedByDefault: e.target.checked })}
                            label="Start expanded on the download page"
                          />
                        </div>
                      </MenuItem>
                    ),
                  },
                ]}
                // On phones, stays on the folder's own line: at the end of an open folder it looks like the last file's.
                className="max-sm:bottom-0 max-sm:row-[2/3]"
              />
            ) : null}
            <RowContent onClick={() => setExpanded(!expanded)} contentEditable={false}>
              {expanded ? <ChevronDown className="size-5" /> : <ChevronRight className="size-5" />}
              <Folder pack="filled" className="type-icon size-5" />
              {editing ? (
                <Input
                  type="text"
                  ref={inputRef}
                  defaultValue={node.attrs.name ? String(node.attrs.name) : ""}
                  maxLength={120}
                  placeholder="Folder name"
                  onClick={(e) => e.stopPropagation()}
                  onKeyDown={(e) => {
                    if (e.nativeEvent.isComposing || e.nativeEvent.keyCode === 229) return; // IME composition
                    if (e.key === "Enter") {
                      updateName(e.currentTarget.value);
                    }
                  }}
                  onBlur={(e) => updateName(e.currentTarget.value)}
                />
              ) : (
                <div>
                  <h4>{folderTitle}</h4>
                </div>
              )}
            </RowContent>
            {showDownloadButton || editor.isEditable ? (
              <RowActions>
                {showDownloadButton ? (
                  <Popover>
                    <PopoverAnchor>
                      <PopoverTrigger asChild>
                        <Button>
                          Download all
                          <ChevronDown className="size-5" />
                        </Button>
                      </PopoverTrigger>
                    </PopoverAnchor>
                    <PopoverContent sideOffset={4}>
                      <div className="grid gap-2">
                        {downloading ? (
                          <Button disabled>
                            <LoadingSpinner />
                            Zipping files...
                          </Button>
                        ) : isTuple(downloadableFiles, 1) ? (
                          <NavigationButton
                            href={downloadableFiles[0].url ?? undefined}
                            download={downloadableFiles[0].display_name}
                            target="_blank"
                            rel="noopener noreferrer"
                          >
                            Download file
                          </NavigationButton>
                        ) : (
                          <Button onClick={() => void download()}>Download as ZIP</Button>
                        )}
                        <Button disabled={downloading} onClick={() => void saveToDropbox()}>
                          <DropboxIcon pack="brands" className="size-5" />
                          Save to Dropbox
                        </Button>
                      </div>
                    </PopoverContent>
                  </Popover>
                ) : null}
                {editor.isEditable ? (
                  <Button
                    size="icon"
                    aria-label="Edit"
                    onMouseDown={(e) => {
                      // NoOp if the user is already editing the name since it will
                      // automatically blur the input
                      if (editing) return;

                      // Prevent Tiptap selecting the node since it causes state mismatch errors
                      e.stopPropagation();

                      setEditing(true);
                      requestAnimationFrame(() => inputRef.current?.focus());
                    }}
                  >
                    {editing ? <Check className="size-5" /> : <Pencil className="size-5" />}
                  </Button>
                ) : null}
              </RowActions>
            ) : null}
            <RowDetails
              role="group"
              data-child-area
              className={classNames({ hidden: !expanded }, editor.isEditable && "sm:pl-6")}
            >
              {hasStreamable ? (
                <NodeViewContent id={uid} />
              ) : (
                <Rows>
                  <NodeViewContent id={uid} />
                </Rows>
              )}
            </RowDetails>
          </Row>
        </NodeActionsWrapper>
      </Rows>
    </NodeViewWrapper>
  );
};

export const FileEmbedGroup = TiptapNode.create<{ getConfig: () => FileGroupConfig }, FileEmbedGroupStorage>({
  name: "fileEmbedGroup",
  content: "fileEmbed+",
  group: "block",
  selectable: true,
  draggable: true,
  atom: true,
  addAttributes: () => ({
    uid: { isRequired: true },
    name: {
      default: null,
      // Explicitly parse to keep the value as String. Tiptap by default tries
      // to coerce the value automatically and converts `1.0` or `1` to a
      // number.
      parseHTML: (element) => element.getAttribute("name"),
    },
    // Seller setting: start this folder expanded on the buyer download page.
    // Explicitly parse to a Boolean since HTML attributes are strings.
    expandedByDefault: {
      default: false,
      parseHTML: (element) => element.getAttribute("expandedByDefault") === "true",
    },
  }),
  parseHTML: () => [{ tag: "file-embed-group" }],
  renderHTML: ({ HTMLAttributes }) => ["file-embed-group", HTMLAttributes, 0],
  addStorage: () => ({ lastCreatedUid: null }),
  // A slice arriving from outside (paste, drag or browser drop) carries the source folder's `uid`,
  // its identity wherever it is looked up, so a copy of a folder already on the page gets a fresh
  // one. A folder the drag is moving keeps its own: `transformCopied` reparses the dragged slice,
  // so a moved node is no longer the object the page holds.
  addProseMirrorPlugins() {
    // Uids the drag in flight is moving rather than copying.
    let movingUids = new Set<string>();
    return [
      new Plugin({
        props: {
          // The drop event reaches this prop before ProseMirror applies the drop, so `view.dragging`
          // still holds the drag and its move flag.
          handleDOMEvents: {
            drop: (view) => {
              movingUids = new Set<string>();
              if (!view.dragging?.move) return false;
              view.dragging.slice.content.descendants((node) => {
                if (node.type.name === FileEmbedGroup.name) movingUids.add(assertString(node.attrs.uid));
              });
              return false;
            },
            // A drop ProseMirror never transforms must not leave uids behind for a later paste.
            dragend: () => {
              movingUids = new Set<string>();
              return false;
            },
          },
          transformPasted: (slice, view) => {
            const moving = movingUids;
            movingUids = new Set<string>();
            const onPage = new Map<string, ProseMirrorNode>();
            view.state.doc.descendants((node) => {
              if (node.type.name === FileEmbedGroup.name) onPage.set(assertString(node.attrs.uid), node);
            });
            const rewrite = (node: ProseMirrorNode): ProseMirrorNode => {
              if (node.childCount === 0) return node;
              const children: ProseMirrorNode[] = [];
              for (let i = 0; i < node.childCount; i++) children.push(rewrite(node.child(i)));
              const content = Fragment.fromArray(children);
              if (node.type.name !== FileEmbedGroup.name) return node.copy(content);
              const uid = assertString(node.attrs.uid);
              // Moved, not copied: this node is on the page and the drop is relocating it.
              if (!onPage.get(uid) || moving.has(uid)) return node.copy(content);
              return node.type.create({ ...node.attrs, uid: GuidGenerator.generate() }, content, node.marks);
            };
            const children: ProseMirrorNode[] = [];
            for (let i = 0; i < slice.content.childCount; i++) children.push(rewrite(slice.content.child(i)));
            return new Slice(Fragment.fromArray(children), slice.openStart, slice.openEnd);
          },
        },
      }),
    ];
  },
  addNodeView() {
    const renderer = ReactNodeViewRenderer((props: NodeViewProps) =>
      FileEmbedGroupNodeView({
        ...props,
        config: this.options.getConfig(),
      }),
    );
    return (props) => {
      const view = renderer(props);
      if ("contentDOM" in view && view.contentDOM) view.contentDOM.style.display = "contents";
      return view;
    };
  },
  addCommands() {
    return {
      insertFileEmbedGroup:
        (options) =>
        ({ state, dispatch }) => {
          const transaction = state.tr;
          const { content, pos } = options;
          const uid = GuidGenerator.generate();
          const node = this.type.create({ uid }, content);
          this.storage.lastCreatedUid = uid;
          const insertAt = Math.min(Math.max(pos, 0), transaction.doc.content.size);
          transaction.insert(insertAt, node);
          // A block inserted inside a text block splits it, so the group can land after `insertAt`.
          const insertedEnd = endOfNodeWithUid(transaction.doc, uid) ?? insertAt + node.nodeSize;
          transaction.setSelection(selectionAfterInsertedNode(transaction.doc, insertedEnd));
          dispatch?.(transaction);
          return true;
        },
    };
  },
});
