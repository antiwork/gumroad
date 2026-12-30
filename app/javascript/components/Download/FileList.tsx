import {
  Amazon,
  ArrowDown,
  CheckCircle,
  ChevronDown,
  ChevronRight,
  FolderOpen,
  PauseCircle,
  PlayCircle,
} from "@boxicons/react";
import cx from "classnames";
import { throttle } from "lodash-es";
import * as React from "react";

import { createConsumptionEvent } from "$app/data/consumption_analytics";
import { trackMediaLocationChanged } from "$app/data/media_location";
import { trackUserActionEvent } from "$app/data/user_action_event";
import { cast } from "$app/utils/cast";
import { classNames } from "$app/utils/classNames";
import { humanizedDuration } from "$app/utils/duration";
import FileUtils from "$app/utils/file";
import { dispatchMediaPlaybackState } from "$app/utils/media_playback";
import { isFinishedMediaLocation, isResumableMediaLocation, persistableMediaLocation } from "$app/utils/mediaLocation";
import { asyncVoid } from "$app/utils/promise";
import { assertResponseError, request, ResponseError } from "$app/utils/request";
import { videoFrameIsPortrait, videoFrameStyle } from "$app/utils/videoFrame";
import { createPlayer, type VideoPlayer } from "$app/utils/videoPlayer";

import { Button, NavigationButton } from "$app/components/Button";
import { AudioPlayerContainer } from "$app/components/DownloadPage/AudioPlayerContainer";
import {
  useHasStoreTheme,
  useIsMobileAppView,
  useMediaUrls,
  usePurchaseInfo,
} from "$app/components/DownloadPage/WithContent";
import { FileKindIcon, FileRowContent } from "$app/components/FileRowContent";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { Modal } from "$app/components/Modal";
import { PlayVideoIcon } from "$app/components/PlayVideoIcon";
import { ProgressPie } from "$app/components/ProgressPie";
import { showAlert } from "$app/components/server-components/Alert";
import { Fieldset, FieldsetDescription } from "$app/components/ui/Fieldset";
import { InlineList } from "$app/components/ui/InlineList";
import { Input } from "$app/components/ui/Input";
import { LinkButton } from "$app/components/ui/LinkButton";
import { ProductCard, ProductCardFigure, ProductCardHeader } from "$app/components/ui/ProductCard";
import { Row, RowActions, RowContent, RowDetails, Rows } from "$app/components/ui/Rows";
import { useOnOutsideClick } from "$app/components/useOnOutsideClick";
import { isMobileAppAudioPlayerInfo, useReactNativeMessage } from "$app/components/useReactNativeMessage";
import { useRefToLatest } from "$app/components/useRefToLatest";
import { WithTooltip } from "$app/components/WithTooltip";

import { NativeAppLink, TrackClick } from "./Interactions";

import thumbnailPlaceholder from "$assets/images/placeholders/product-cover.png";

export type SubtitleFile = {
  url: string;
  file_name: string;
  extension: string;
  language: string;
  file_size: number | null;
  download_url: string;
  signed_url: string;
  vtt_url: string;
};

type LatestMediaLocation = { location: number; timestamp: string };
export type FileItem = {
  type: "file";
  id: string;
  file_name: string;
  description: string | null;
  extension: string;
  file_size: number | null;
  pagelength: number | null;
  duration: number | null;
  content_length: number | null;
  download_url: string | null;
  // Set on the zip a promoted web build (a game, an interactive course) put in the content, so the
  // row can say so instead of reading like a file the seller uploaded by hand. Null otherwise.
  web_build?: { number: number; status: string; playable: boolean } | null;
  // False when the shared folder ZIP leaves the file out, such as a file downloadable only through a grant.
  archivable?: boolean;
  // Set for images a browser can draw; it opens the original file, not the thumbnail.
  view_url?: string | null;
  latest_media_location: LatestMediaLocation | null;
  stream_url: string | null;
  external_link_url: string | null;
  kindle_data: { email: string | null; icon_url: string } | null;
  read_url: string | null;
  subtitle_files?: SubtitleFile[];
  pdf_stamp_enabled: boolean;
  processing: boolean;
  thumbnail_url: string | null;
  // Pixel dimensions of the video, when we know them. Used to shape the player
  // frame to the file's real aspect ratio; null for non-video files and for
  // older uploads whose dimensions were never recorded.
  width?: number | null;
  height?: number | null;
  isbn?: string | null;
};
export type FolderItem = {
  type: "folder";
  id: string;
  name: string;
  // Per-folder seller setting: start this folder open on the download page.
  expanded_by_default?: boolean;
  children: FileItem[];
};

type Props = {
  content_items: (FileItem | FolderItem)[];
};
export const FileList = ({ content_items }: Props) => {
  const [playingAudioForId, setPlayingAudioForId] = React.useState<null | string>(null);
  // When the page has exactly one top-level folder, start it expanded so buyers
  // aren't left staring at a single closed chevron hiding all the files.
  const hasSingleTopLevelFolder = content_items.filter((item) => item.type === "folder").length === 1;

  const getFileRow = (file: FileItem) => (
    <FileRow
      key={file.id}
      file={file}
      playingAudioForId={playingAudioForId}
      setPlayingAudioForId={setPlayingAudioForId}
    />
  );

  return (
    <Rows role="tree" aria-label="Files">
      {content_items.map((item) =>
        item.type === "folder" ? (
          <FolderRow
            key={`folder${item.id}`}
            folder={item}
            defaultExpanded={(item.expanded_by_default ?? false) || hasSingleTopLevelFolder}
          >
            {item.children.map((file) => getFileRow(file))}
          </FolderRow>
        ) : (
          getFileRow(item)
        ),
      )}
    </Rows>
  );
};

const FolderRow = ({
  folder,
  children,
  defaultExpanded = false,
}: {
  folder: FolderItem;
  children: React.ReactNode;
  defaultExpanded?: boolean;
}) => {
  const [isExpanded, setIsExpanded] = React.useState(defaultExpanded);

  return (
    <Row role="treeitem" aria-expanded={isExpanded}>
      <RowContent onClick={() => setIsExpanded(!isExpanded)}>
        {isExpanded ? <ChevronDown className="size-5" /> : <ChevronRight className="size-5" />}
        <FolderOpen pack="filled" className="type-icon size-5" />
        <h4>{folder.name}</h4>
      </RowContent>
      <RowDetails role="group" className={classNames({ hidden: !isExpanded })}>
        {children}
      </RowDetails>
    </Row>
  );
};

export const imageThumbnailUrlFor = (file: FileItem) => (file.view_url ? file.thumbnail_url : null);

export const shouldShowSubtitlesForFile = (file: FileItem) =>
  file.stream_url != null && file.download_url != null && file.subtitle_files != null && file.subtitle_files.length > 0;

export const FileRow = ({
  file,
  playingAudioForId,
  setPlayingAudioForId,
  isEmbed = false,
  isTreeItem = true,
  collapsed: initialCollapsed = false,
  reserveThumbnailSlot = false,
  card = false,
  className,
}: {
  file: FileItem;
  playingAudioForId: null | string;
  setPlayingAudioForId: (id: null | string) => void;
  isEmbed?: boolean;
  isTreeItem?: boolean;
  collapsed?: boolean;
  reserveThumbnailSlot?: boolean;
  // A tile in a grid page: the same controls and drawers as the row, under the file's thumbnail.
  card?: boolean;
  className?: string | undefined;
}) => {
  const isMobileAppWebView = useIsMobileAppView();
  // On a page with the store theme, the file's main button wears the store's highlight color.
  const actionColor = useHasStoreTheme() ? "accent" : "primary";
  const purchaseInfo = usePurchaseInfo();
  const [allMediaUrls, setAllMediaUrls] = useMediaUrls();
  const [isFetchingMediaUrls, setIsFetchingMediaUrls] = React.useState(false);
  const [isShowingKindleDrawer, setIsShowingKindleDrawer] = React.useState(false);
  const toggleKindleDrawer = () => setIsShowingKindleDrawer((current) => !current);
  const closeKindleDrawer = () => setIsShowingKindleDrawer(false);
  const [isShowingAudioDrawer, setIsShowingAudioDrawer] = React.useState(false);
  const toggleAudioDrawer = () => setIsShowingAudioDrawer((current) => !current);
  const savedLocation = file.latest_media_location?.location;
  const [resumeLocation, setResumeLocation] = React.useState(
    isResumableMediaLocation(savedLocation, file.content_length ?? file.duration) ? savedLocation : 0,
  );
  React.useEffect(() => {
    setResumeLocation(
      isResumableMediaLocation(savedLocation, file.content_length ?? file.duration) ? savedLocation : 0,
    );
  }, [savedLocation, file.content_length, file.duration]);
  const [isExpanded, setIsExpanded] = React.useState(false);
  const [isCollapsed, setIsCollapsed] = React.useState(initialCollapsed);
  const [isVideoWide, setIsVideoWide] = React.useState(false);
  const [isViewingImage, setIsViewingImage] = React.useState(false);
  const downloadUrl = file.download_url;
  const downloadButton = downloadUrl ? (
    <TrackClick eventName="download_click" file={file}>
      <NavigationButton href={downloadUrl}>Download</NavigationButton>
    </TrackClick>
  ) : null;
  // Saves belong to a purchase, so a link without one (an imported customer's) has no Play.
  const canPlayWebBuild = Boolean(file.web_build?.playable && purchaseInfo.purchaseId);
  const streamUrl = file.stream_url;
  const externalLinkUrl = file.external_link_url;
  const mediaUrls = allMediaUrls[file.id] ?? [];
  const fetchMediaUrls = async () => {
    try {
      if (isFetchingMediaUrls) return;
      setIsFetchingMediaUrls(true);
      const response = await request({
        url: Routes.url_redirect_media_urls_path(purchaseInfo.token, {
          params: { file_ids: [file.id] },
        }),
        method: "GET",
        accept: "json",
      });
      if (!response.ok) throw new ResponseError();
      const urls = cast<Record<string, string[]>>(await response.json());
      if (!urls[file.id]?.length) throw new ResponseError();
      setAllMediaUrls((prev) => ({ ...prev, ...urls }));
    } finally {
      setIsFetchingMediaUrls(false);
    }
  };

  const playAudio = () => {
    if (!isShowingAudioDrawer) setPlayingAudioForId(file.id);
    if (isShowingAudioDrawer && playingAudioForId === file.id) setPlayingAudioForId(null);
    toggleAudioDrawer();
  };

  if (isMobileAppWebView && FileUtils.isAudioExtension(file.extension)) {
    return <MobileAppAudioFileRow file={file} />;
  }

  const isEmbeddedVideo = isEmbed && !!streamUrl;
  const viewUrl = file.view_url ?? null;
  const imageThumbnailUrl = imageThumbnailUrlFor(file);

  const details = (
    <>
      {/* A hostable build is a zip a browser runs, not a document to read in place, so the
          row says what it is before the buyer downloads it. */}
      {file.web_build ? <li>Web app, version {file.web_build.number}</li> : null}

      {file.extension ? <li>{file.extension}</li> : null}

      {externalLinkUrl ? <li>{externalLinkUrl}</li> : null}

      {file.file_size ? <li>{FileUtils.getFullFileSizeString(file.file_size)}</li> : null}

      {file.pagelength ? (
        <li>
          {file.pagelength} {file.pagelength === 1 ? "page" : "pages"}
        </li>
      ) : null}

      {file.isbn ? <li>ISBN: {file.isbn}</li> : null}

      {file.duration ? <li>{humanizedDuration(file.duration)}</li> : null}
    </>
  );

  const actions = (
    <>
      {file.latest_media_location && file.content_length ? (
        <div>
          <ProgressPie progress={file.latest_media_location.location / file.content_length} />
        </div>
      ) : null}

      {/* A game wants the whole window and the keyboard, so it gets its own tab, like Watch. Not
          wrapped in TrackClick: in the mobile apps that hands the tap to native file handling. */}
      {canPlayWebBuild ? (
        <NavigationButton
          color={actionColor}
          href={Routes.url_redirect_play_path(purchaseInfo.token)}
          target="_blank"
          onClick={() => void trackUserActionEvent("play_click")}
        >
          Play
        </NavigationButton>
      ) : null}

      {downloadButton}

      {viewUrl ? <Button onClick={() => setIsViewingImage(true)}>View</Button> : null}

      {!isEmbed && streamUrl != null ? (
        <TrackClick eventName="stream_click" file={file} resumeAt={resumeLocation || 0} contentLength={file.duration}>
          <NavigationButton color={actionColor} href={streamUrl} target="_blank">
            {isFinishedMediaLocation(file.latest_media_location?.location, file.content_length ?? file.duration)
              ? "Watch again"
              : "Watch"}
          </NavigationButton>
        </TrackClick>
      ) : null}

      {isEmbeddedVideo && isCollapsed ? (
        <Button color={actionColor} onClick={() => setIsCollapsed(false)}>
          Play
        </Button>
      ) : null}

      {externalLinkUrl !== null ? (
        <TrackClick eventName="external_link_click" file={file}>
          <NavigationButton color={actionColor} href={externalLinkUrl} target="_blank">
            Open
          </NavigationButton>
        </TrackClick>
      ) : null}

      {FileUtils.isAudioExtension(file.extension) ? (
        <TrackClick eventName="play_click" file={file}>
          <Button
            color={isShowingAudioDrawer ? undefined : actionColor}
            aria-label="Play Button"
            disabled={isFetchingMediaUrls}
            onClick={asyncVoid(async () => {
              if (mediaUrls.length === 0) {
                try {
                  await fetchMediaUrls();
                  playAudio();
                } catch (e) {
                  assertResponseError(e);
                  showAlert("Sorry, something went wrong. Please try again.", "error");
                }
              } else {
                playAudio();
              }
            })}
          >
            {isShowingAudioDrawer
              ? "Close"
              : isFinishedMediaLocation(file.latest_media_location?.location, file.content_length ?? file.duration)
                ? "Play again"
                : "Play"}
          </Button>
        </TrackClick>
      ) : null}

      {file.kindle_data != null && !file.processing ? (
        <TrackClick eventName="send_to_kindle_click" file={file}>
          <Button color="kindle" onClick={toggleKindleDrawer}>
            <Amazon pack="brands" className="size-5" />
            Send to Kindle
          </Button>
        </TrackClick>
      ) : null}

      {/* Reading signs the unstamped original, so it stays clickable while a stamped copy is
          being prepared — which is the only action a stream_only PDF has. */}
      {file.read_url != null ? (
        <NativeAppLink file={file}>
          <NavigationButton color={actionColor} href={file.read_url}>
            {file.latest_media_location != null && file.latest_media_location.location === file.content_length
              ? "Read again"
              : "Read"}
          </NavigationButton>
        </NativeAppLink>
      ) : null}
    </>
  );

  const drawers = (
    <>
      {viewUrl ? (
        <Modal
          open={isViewingImage}
          onClose={() => setIsViewingImage(false)}
          title={file.file_name}
          footer={downloadButton}
          className="max-w-[calc(100vw-2rem)] max-sm:w-[calc(100vw-2rem)]"
        >
          <OriginalImage src={viewUrl} alt={file.file_name} />
        </Modal>
      ) : null}

      {FileUtils.isAudioExtension(file.extension) && isShowingAudioDrawer ? (
        <RowDetails className="drawer">
          <AudioPlayerContainer
            fileId={file.id}
            playingAudioForId={playingAudioForId}
            setPlayingAudioForId={setPlayingAudioForId}
            resumeLocation={resumeLocation}
            setResumeLocation={setResumeLocation}
            contentLength={file.content_length}
          />
        </RowDetails>
      ) : null}

      {file.kindle_data != null && isShowingKindleDrawer ? (
        <SendToKindleContainer
          fileId={file.id}
          email={file.kindle_data.email}
          token={purchaseInfo.token}
          onDone={closeKindleDrawer}
        />
      ) : null}

      {shouldShowSubtitlesForFile(file) ? (
        <RowDetails role="group" className={classNames({ hidden: !isExpanded && !card })}>
          <Rows role="list">
            {file.subtitle_files?.map((subtitleFile) => (
              <SubtitleRow key={subtitleFile.url} subtitleFile={subtitleFile} />
            ))}
          </Rows>
        </RowDetails>
      ) : null}

      {file.description?.trim() ? <p style={{ whiteSpace: "pre-wrap" }}>{file.description}</p> : null}
    </>
  );

  if (card) {
    // A video's own still counts too; the tile links to the player instead of embedding one.
    const cardThumbnailUrl = imageThumbnailUrl ?? (streamUrl ? file.thumbnail_url : null);
    return (
      <ProductCard role="listitem" className={classNames("h-full hover:shadow-none", className)}>
        <ProductCardFigure
          className={classNames(
            "tailwind-override aspect-4/3",
            "bg-none",
            cardThumbnailUrl ? null : "flex items-center justify-center bg-active-bg",
          )}
        >
          {cardThumbnailUrl ? (
            <img src={cardThumbnailUrl} alt="" />
          ) : (
            <FileKindIcon extension={file.extension} className="size-10" />
          )}
        </ProductCardFigure>
        <ProductCardHeader className="border-b-0">
          <div>
            <h4 className="line-clamp-2 wrap-anywhere">
              {file.extension === "URL" && externalLinkUrl ? (
                <a href={externalLinkUrl} target="_blank" rel="noopener noreferrer">
                  {file.file_name}
                </a>
              ) : (
                file.file_name
              )}
            </h4>
            <InlineList className="text-sm">{details}</InlineList>
          </div>
          {/* Stacked at the card's full width: sized to their labels, the buttons of a narrow card
              wrapped into a ragged column. */}
          <RowActions className="mt-auto flex-col flex-nowrap items-stretch">{actions}</RowActions>
          {drawers}
        </ProductCardHeader>
      </ProductCard>
    );
  }

  return (
    <Row
      className={cx({ embed: isEmbed, "video-wide": isEmbeddedVideo && !isCollapsed && isVideoWide }, className)}
      role={isTreeItem || shouldShowSubtitlesForFile(file) ? "treeitem" : undefined}
      aria-expanded={shouldShowSubtitlesForFile(file) ? isExpanded : undefined}
    >
      {isEmbeddedVideo && !isCollapsed ? (
        <RowDetails asChild>
          <VideoEmbedPreview
            file={file}
            resumeLocation={resumeLocation}
            setResumeLocation={setResumeLocation}
            fetchMediaUrls={fetchMediaUrls}
            isFetchingMediaUrls={isFetchingMediaUrls}
            autoPlay={initialCollapsed}
            isWide={isVideoWide}
            onToggleWide={() => setIsVideoWide((wide) => !wide)}
            onResetWide={() => setIsVideoWide(false)}
          />
        </RowDetails>
      ) : null}
      <RowContent onClick={() => setIsExpanded(!isExpanded)}>
        {shouldShowSubtitlesForFile(file) ? (
          isExpanded ? (
            <ChevronDown className="size-5" />
          ) : (
            <ChevronRight className="size-5" />
          )
        ) : null}
        {isEmbeddedVideo && file.thumbnail_url && isCollapsed ? (
          <div className="thumbnail">
            <img src={file.thumbnail_url} />
          </div>
        ) : null}
        <FileRowContent
          extension={file.extension}
          name={file.file_name}
          externalLinkUrl={externalLinkUrl}
          hideIcon={isEmbeddedVideo}
          thumbnailUrl={imageThumbnailUrl}
          reserveThumbnailSlot={reserveThumbnailSlot}
          details={details}
        />
      </RowContent>

      <RowActions className={cx({ "max-sm:flex-col max-sm:items-stretch": canPlayWebBuild })}>{actions}</RowActions>

      {drawers}
    </Row>
  );
};

// Shown at 1:1 so texture buyers can judge texel detail; phones fit it to the screen instead.
const OriginalImage = ({ src, alt }: { src: string; alt: string }) => {
  const [status, setStatus] = React.useState<"loading" | "loaded" | "failed">("loading");
  if (status === "failed") return <p>This image could not be shown. Download it to open it.</p>;
  return (
    <div className="min-h-0 overflow-auto">
      {status === "loading" ? <LoadingSpinner className="mx-auto size-8" /> : null}
      <img
        src={src}
        alt={alt}
        onLoad={() => setStatus("loaded")}
        onError={() => setStatus("failed")}
        className={cx("max-w-none max-sm:h-auto max-sm:max-w-full", { hidden: status === "loading" })}
      />
    </div>
  );
};

const useGlobalCustomEventListener = (eventName: string, eventHandler: (evt: Event) => void) => {
  // The event handler here is stashed into a reference to allow us to replace the event handler
  // without tearing down & setting up a new event listener when the event handler changes.
  const handlerRef = useRefToLatest(eventHandler);

  React.useEffect(() => {
    const handle = (evt: Event) => {
      const currentHandler = handlerRef.current;
      currentHandler(evt);
    };

    window.addEventListener(eventName, handle);

    return () => window.removeEventListener(eventName, handle);
  }, [eventName]);
};

const TOUCH_AND_HOLD_TIMEOUT_IN_MS = 500;
const useTouchAndHold = ({ onFinish, onCancel }: { onFinish: () => void; onCancel: () => void }) => {
  const [timeoutId, setTimeoutId] = React.useState<null | ReturnType<typeof setTimeout>>(null);

  const onTouchStart = () => {
    if (timeoutId !== null) {
      clearTimeout(timeoutId);
      setTimeoutId(null);
      onCancel();
      return;
    }
    setTimeoutId(
      setTimeout(() => {
        onFinish();
        setTimeoutId(null);
      }, TOUCH_AND_HOLD_TIMEOUT_IN_MS),
    );
  };

  const onTouchEnd = () => {
    if (timeoutId !== null) {
      clearTimeout(timeoutId);
      setTimeoutId(null);
      onCancel();
    }
  };

  return { onTouchStart, onTouchEnd };
};

const MobileAppAudioFileRow = ({ file }: { file: FileItem }) => {
  const [isPlaying, setIsPlaying] = React.useState(false);
  const [latestMediaLocation, setLatestMediaLocation] = React.useState<number | null>(
    file.latest_media_location?.location ?? null,
  );

  useGlobalCustomEventListener("mobile_app_audio_player_info", (evt) => {
    if (!(evt instanceof CustomEvent)) return;
    const data: unknown = evt.detail;
    if (!isMobileAppAudioPlayerInfo(data) || data.fileId !== file.id) return;
    setIsPlaying(data.isPlaying);
    setLatestMediaLocation(parseFloat(data.latestMediaLocation ?? "0"));
  });

  useReactNativeMessage((data) => {
    if (data.type === "mobileAppAudioPlayerInfo" && data.payload.fileId === file.id) {
      setIsPlaying(data.payload.isPlaying);
      setLatestMediaLocation(parseFloat(data.payload.latestMediaLocation ?? "0"));
    }
  });

  const [showTooltip, setShowTooltip] = React.useState(false);
  const touchAndHoldEventListeners = useTouchAndHold({
    onFinish: () => setShowTooltip(true),
    // Hide the tooltip after a short delay so it doesn't toggle the playback on short-tap which depends on the 'showTooltip' state
    onCancel: () => setTimeout(() => setShowTooltip(false), 100),
  });
  const selfRef = React.useRef<HTMLDivElement>(null);
  useOnOutsideClick([selfRef], () => setShowTooltip(false));

  const isCompleted =
    latestMediaLocation && latestMediaLocation > 0 && file.duration && latestMediaLocation >= file.duration;

  return (
    <Row ref={selfRef} className="embed" {...touchAndHoldEventListeners}>
      <WithTooltip tip={showTooltip ? file.file_name : null} position="top">
        <TrackClick
          eventName="play_click"
          file={showTooltip ? null : file} // Prevent playback when showing tooltip
          type="audio"
          isPlaying={isPlaying}
          resumeAt={latestMediaLocation || 0}
          // While duration analysis is pending this sends contentLength: null, which every
          // native receiver treats as "length unknown": the iOS app's `as? String` cast fails
          // on null so it keeps content_length nil (sending "0" would instead force every
          // resume back to 0:00), the Android bridge never reads this field, and the React
          // Native app types the field as nullable and sources track length from the API.
          contentLength={file.duration}
        >
          <RowContent asChild>
            <button
              className="content all-unset"
              style={{
                gridColumn: "3 span",
                userSelect: "none",
                WebkitUserSelect: "none",
                WebkitTouchCallout: "none",
                outline: "none",
              }}
            >
              <FileRowContent
                hideIcon
                extension={file.extension}
                name={file.file_name}
                externalLinkUrl={file.external_link_url}
                details={
                  <>
                    {file.extension ? <li>{file.extension}</li> : null}
                    {file.file_size ? <li>{FileUtils.getFullFileSizeString(file.file_size)}</li> : null}
                    {/* Duration is filled in asynchronously by AnalyzeFileWorker after upload.
                        Playback never needs it, so we simply omit it until it's available. */}
                    {file.duration ? <li>{humanizedDuration(file.duration)}</li> : null}
                  </>
                }
              />
            </button>
          </RowContent>
        </TrackClick>
      </WithTooltip>
      <RowActions style={{ gridColumn: "4", gap: "var(--spacer-4)", flexWrap: "nowrap" }}>
        {file.download_url ? (
          <TrackClick eventName="download_click" file={file}>
            <button aria-label="Download" className="cursor-pointer all-unset">
              <ArrowDown className="type-icon size-5" />
            </button>
          </TrackClick>
        ) : null}
        <TrackClick
          eventName="play_click"
          file={file}
          type="audio"
          isPlaying={isPlaying}
          resumeAt={latestMediaLocation || 0}
          contentLength={file.duration}
        >
          {isPlaying ? (
            <button aria-label="Pause" className="cursor-pointer all-unset">
              <PauseCircle
                className="type-icon size-5"
                style={{ width: "var(--big-icon-size)", height: "var(--big-icon-size)" }}
              />
            </button>
          ) : isCompleted ? (
            <button aria-label="Play" className="cursor-pointer all-unset">
              <CheckCircle
                className="type-icon size-5 text-muted"
                style={{ width: "var(--big-icon-size)", height: "var(--big-icon-size)" }}
              />
            </button>
          ) : (
            <button aria-label="Play" className="cursor-pointer all-unset">
              <PlayCircle
                className="type-icon size-5"
                style={{ width: "var(--big-icon-size)", height: "var(--big-icon-size)" }}
              />
            </button>
          )}
        </TrackClick>
      </RowActions>
      <RowDetails>
        {!isCompleted &&
        latestMediaLocation !== null &&
        (isPlaying || latestMediaLocation > 0) &&
        file.duration &&
        file.duration > 0 ? (
          <div style={{ display: "grid", gridColumn: "4 span", gap: "var(--spacer-1)" }}>
            <meter
              value={latestMediaLocation / file.duration}
              className={classNames(
                "h-1 w-full appearance-none rounded border-0 bg-active-bg [&::-moz-meter-bar]:rounded [&::-webkit-meter-bar]:contents [&::-webkit-meter-inner-element]:contents [&::-webkit-meter-optimum-value]:rounded",
                isPlaying
                  ? "[&::-moz-meter-bar]:[background:var(--color-accent)] [&::-webkit-meter-optimum-value]:[background:var(--color-accent)]"
                  : "[&::-moz-meter-bar]:[background:currentColor] [&::-webkit-meter-optimum-value]:[background:currentColor]",
              )}
            />
            <small className="block">{humanizedDuration(file.duration - latestMediaLocation)} left</small>
          </div>
        ) : null}
        {file.description?.trim() ? (
          <p style={{ gridColumn: "4 span", whiteSpace: "pre-wrap" }}>{file.description}</p>
        ) : null}
      </RowDetails>
    </Row>
  );
};

const LOCATION_TRACK_EVENT_DELAY = 10000;

type VideoEmbedPreviewProps = {
  file: FileItem;
  resumeLocation: number;
  setResumeLocation: (location: number) => void;
  fetchMediaUrls: () => Promise<void>;
  isFetchingMediaUrls: boolean;
  autoPlay?: boolean;
  isWide: boolean;
  onToggleWide: () => void;
  onResetWide: () => void;
  className?: string;
};
const VideoEmbedPreview = ({
  file,
  resumeLocation,
  setResumeLocation,
  fetchMediaUrls,
  isFetchingMediaUrls,
  autoPlay = false,
  isWide,
  onToggleWide,
  onResetWide,
  className,
}: VideoEmbedPreviewProps) => {
  const [isVideoPlayerShowing, setIsVideoPlayerShowing] = React.useState(false);
  const [didPlayerFailToLoad, setDidPlayerFailToLoad] = React.useState(false);
  const duration = React.useRef(0);
  const videoPlayerId = `video-player-${file.id}`;
  const { purchaseId, redirectId, token, videoCastingEnabled } = usePurchaseInfo();
  const [allMediaUrls] = useMediaUrls();
  const mediaUrls = allMediaUrls[file.id] ?? [];
  const trackMediaLocation = React.useCallback((position: number) => {
    if (purchaseId === null) return;
    const length = file.content_length ?? file.duration ?? duration.current;
    setResumeLocation(isFinishedMediaLocation(position, length) ? 0 : position);
    void trackMediaLocationChanged({
      urlRedirectId: redirectId,
      productFileId: file.id,
      purchaseId,
      location: persistableMediaLocation(position, file.content_length ?? file.duration ?? duration.current),
    });
  }, []);
  const throttledTrackMediaLocation = React.useCallback(throttle(trackMediaLocation, LOCATION_TRACK_EVENT_DELAY), []);

  // lodash throttle's trailing call stays queued for up to 10s, so without this a position from an
  // embed that is already gone lands after a newer one and moves the saved position backwards.
  React.useEffect(() => () => throttledTrackMediaLocation.cancel(), [throttledTrackMediaLocation]);

  React.useEffect(() => {
    if (!mediaUrls.length || !isVideoPlayerShowing) return;
    // Setting up the player is asynchronous (its code is fetched on first use), so the embed
    // can be hidden or unmounted before setup finishes. Anything that runs after that point
    // belongs to a player the buyer can no longer see, and must not tell the page a video is
    // playing — that would leave the page's position poll stopped with nothing playing.
    let isCurrentPlayer = true;
    const publishPlaybackState = (isPlaying: boolean) => {
      if (!isCurrentPlayer) return;
      dispatchMediaPlaybackState(videoPlayerId, isPlaying);
    };
    let player: VideoPlayer | null = null;
    void createPlayer(videoPlayerId, {
      showQualityControl: true,
      playlist: [
        {
          sources: mediaUrls.map((url) => ({ file: url })),
          tracks: file.subtitle_files?.map((subtitleFile) => ({
            // The serve-time SRT→VTT endpoint, not the raw uploaded file — iOS
            // Safari's native caption renderer needs explicit VTT cue settings
            // to center captions (https://github.com/antiwork/gumroad/issues/6043).
            file: subtitleFile.vtt_url,
            label: subtitleFile.language,
            kind: "captions",
          })),
          castSourceUrl: videoCastingEnabled ? Routes.url_redirect_cast_source_path(token, file.id) : undefined,
        },
      ],
    })
      .then((createdPlayer) => {
        // A player finished loading after its embed went away: throw it away instead of wiring
        // up callbacks that would report playback for something nobody is watching.
        if (!isCurrentPlayer) {
          createdPlayer.remove();
          return;
        }
        player = createdPlayer;
        let initialSeekDone = false;
        createdPlayer
          .on("ready", () => createdPlayer.play())
          .on("play", () => {
            // Tells the page a video is playing so it can pause its own position poll — the
            // player already reports the position below. See utils/media_playback.ts.
            publishPlaybackState(true);

            if (initialSeekDone) return;

            void createConsumptionEvent({
              eventType: "watch",
              urlRedirectId: redirectId,
              productFileId: file.id,
              purchaseId,
            });
            duration.current = createdPlayer.getDuration();
            createdPlayer.seek(
              isResumableMediaLocation(resumeLocation, file.content_length ?? file.duration ?? duration.current)
                ? resumeLocation
                : 0,
            );
            initialSeekDone = true;
          })
          .on("pause", () => publishPlaybackState(false))
          .on("error", () => publishPlaybackState(false))
          .on("seek", (event) => trackMediaLocation(event.offset))
          .on("time", (event) => throttledTrackMediaLocation(event.position))
          .on("complete", () => {
            throttledTrackMediaLocation.cancel();
            const length = file.content_length ?? file.duration ?? duration.current;
            if (length > 0) trackMediaLocation(length);
            publishPlaybackState(false);
            setIsVideoPlayerShowing(false);
            onResetWide();
          });
      })
      .catch(() => {
        // A player that cannot be set up must not leave the embed blank with no explanation: hand
        // the frame back to the still and say what happened.
        if (!isCurrentPlayer) return;
        setDidPlayerFailToLoad(true);
        setIsVideoPlayerShowing(false);
      });

    // The player is torn down whenever this embed stops being shown (and on unmount), so make
    // sure the page never stays in the "video playing" state with no player around.
    return () => {
      isCurrentPlayer = false;
      player?.remove();
      dispatchMediaPlaybackState(videoPlayerId, false);
    };
  }, [isVideoPlayerShowing]);

  const startPlaying = async () => {
    if (isFetchingMediaUrls) return;
    setDidPlayerFailToLoad(false);
    if (mediaUrls.length === 0) {
      try {
        await fetchMediaUrls();
        setIsVideoPlayerShowing(true);
      } catch (e) {
        assertResponseError(e);
        showAlert("Sorry, something went wrong. Please try again.", "error");
      }
    } else {
      setIsVideoPlayerShowing(true);
    }
  };

  React.useEffect(() => {
    if (autoPlay) {
      void startPlaying();
    }
  }, [autoPlay]);

  const frameStyle = videoFrameStyle(file);

  return isVideoPlayerShowing ? (
    <div className={classNames("preview video-playing", className)} style={frameStyle}>
      <div id={videoPlayerId}></div>
      {!videoFrameIsPortrait(file) ? (
        <button type="button" className="video-size-toggle" aria-pressed={isWide} onClick={onToggleWide}>
          {isWide ? "Normal size" : "Larger player"}
        </button>
      ) : null}
    </div>
  ) : (
    <figure className={classNames("preview", className)} style={frameStyle}>
      <img
        src={file.thumbnail_url ?? thumbnailPlaceholder}
        style={{
          position: "absolute",
          height: "100%",
          // Constrain the still to the frame in both axes. Height alone was
          // enough while every frame was 16:9 like the images themselves, but a
          // portrait frame is narrower than a landscape still, which would then
          // spill out past the row's edges.
          width: "100%",
          // Only a portrait box needs the whole still shown: "cover" there
          // would crop the top and bottom off the subject. Landscape and
          // unknown-dimension boxes keep cropping to fill, so a thumbnail that
          // does not match the video's ratio looks exactly as it does today.
          objectFit: videoFrameIsPortrait(file) ? "contain" : "cover",
          borderRadius: "var(--border-radius-1) var(--border-radius-1) 0 0",
        }}
      />
      {didPlayerFailToLoad ? (
        <div className="absolute inset-0 flex flex-col items-center justify-center gap-2 bg-black/70 p-4 text-center">
          <p role="alert" className="text-white">
            The video player could not load. Please try again.
          </p>
          <LinkButton className="text-white" onClick={() => void startPlaying()}>
            Try again
          </LinkButton>
        </div>
      ) : (
        <TrackClick eventName="watch" file={file} resumeAt={resumeLocation || 0} contentLength={file.duration}>
          <LinkButton
            style={{
              position: "absolute",
              top: "50%",
              left: "50%",
              transform: "translate(-50%, -50%)",
            }}
            disabled={isFetchingMediaUrls}
            onClick={() => void startPlaying()}
            aria-label="Watch"
          >
            {isFetchingMediaUrls ? <LoadingSpinner className="size-16" /> : <PlayVideoIcon />}
          </LinkButton>
        </TrackClick>
      )}
    </figure>
  );
};

const SendToKindleContainer = ({
  token,
  fileId,
  email,
  onDone,
}: {
  token: string;
  fileId: string;
  email: null | string;
  onDone: () => void;
}) => {
  const [emailEntry, setEmailEntry] = React.useState<string>(email || "");
  const [hasError, setHasError] = React.useState(false);

  const sendToKindle = async () => {
    try {
      const response = await request({
        url: Routes.send_to_kindle_path(token),
        method: "POST",
        accept: "json",
        data: { email: emailEntry, file_external_id: fileId },
      });

      const json = cast<{ success: boolean; error?: string }>(await response.json());
      if (!json.success) throw new ResponseError(json.error ?? "Something went wrong.");

      showAlert("It's been sent to your Kindle.", "success");
      onDone();
    } catch (e) {
      assertResponseError(e);
      showAlert(e.message, "error");
      setHasError(true);
    }
  };

  return (
    <div>
      <div className="flex gap-2">
        <Fieldset className="flex-1" state={hasError ? "danger" : undefined}>
          <Input
            type="text"
            value={emailEntry}
            onChange={(evt) => {
              setEmailEntry(evt.target.value);
              setHasError(false);
            }}
            placeholder="e7@kindle.com"
            autoFocus
          />
          <FieldsetDescription>
            You'll need to add noreply@customers.gumroad.com to your{" "}
            <a href="https://www.amazon.com/gp/help/customer/display.html?nodeId=GX9XLEVV8G4DB28H">
              list of approved personal document emails
            </a>
            .
          </FieldsetDescription>
        </Fieldset>
        <Button color="primary" onClick={() => void sendToKindle()} style={{ alignSelf: "flex-start" }}>
          Send
        </Button>
      </div>
    </div>
  );
};

const SubtitleRow = ({ subtitleFile }: { subtitleFile: SubtitleFile }) => (
  <Row role="listitem">
    <RowContent>
      <FileRowContent
        extension={subtitleFile.extension}
        name={`${subtitleFile.file_name} (${subtitleFile.language})`}
        externalLinkUrl={null}
        details={subtitleFile.file_size ? <li>{FileUtils.getFullFileSizeString(subtitleFile.file_size)}</li> : null}
      />
    </RowContent>

    <RowActions>
      <NavigationButton href={subtitleFile.download_url}>Download</NavigationButton>
    </RowActions>
  </Row>
);
