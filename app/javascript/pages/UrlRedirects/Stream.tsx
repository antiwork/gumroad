import { usePage } from "@inertiajs/react";
import { throttle } from "lodash-es";
import * as React from "react";

import { createConsumptionEvent } from "$app/data/consumption_analytics";
import { trackMediaLocationChanged } from "$app/data/media_location";
import { cast } from "$app/utils/cast";
import GuidGenerator from "$app/utils/guid_generator";
import { isFinishedMediaLocation, isResumableMediaLocation, persistableMediaLocation } from "$app/utils/mediaLocation";
import { createPlayer, type VideoPlayer } from "$app/utils/videoPlayer";

import { TranscodingNoticeModal } from "$app/components/Download/TranscodingNoticeModal";

const FAKE_VIDEO_URL_GUID_FOR_OBFUSCATION = "ef64f2fef0d6c776a337050020423fc0";
const LOCATION_TRACK_EVENT_DELAY_MS = 10_000;

type SubtitleFile = {
  file: string;
  label: string;
  kind: "captions";
};

type Video = {
  sources: string[];
  // Null for a file whose key is outside the attachments/<guid>/original layout: there is no guid to
  // obfuscate, and its signed URL carries no placeholder to restore.
  guid: string | null;
  title: string;
  tracks: SubtitleFile[];
  external_id: string;
  latest_media_location: { location: number } | null;
  content_length: number | null;
};

type StreamProps = {
  playlist: Video[];
  index_to_play: number;
  url_redirect_id: string;
  purchase_id: string | null;
  should_show_transcoding_notice: boolean;
  transcode_on_first_sale: boolean;
  video_casting_enabled: boolean;
  token: string;
};

function Stream() {
  const {
    playlist: initialPlaylist,
    index_to_play,
    url_redirect_id,
    purchase_id,
    should_show_transcoding_notice,
    transcode_on_first_sale,
    video_casting_enabled,
    token,
  } = cast<StreamProps>(usePage().props);

  const containerRef = React.useRef<HTMLDivElement>(null);

  // Deliberately a plain useEffect rather than useRunOnce: this creates a video player and a
  // throttled tracking callback that both have to be torn down when the component unmounts, and
  // useRunOnce ignores a returned cleanup (it now warns in development when a callback returns one).
  // The effect body still runs only once per mount because it depends on nothing that changes.
  React.useEffect(() => {
    // Player setup is async, so the component can unmount before createPlayer resolves. Without
    // this flag the resolved player would be installed into a dead component and never removed,
    // leaving the video element and its listeners attached for the rest of the page's life.
    let isCancelled = false;
    let playerToRemove: VideoPlayer | undefined;
    let flushTracking: (() => void) | undefined;

    const setUpPlayer = async () => {
      if (!containerRef.current) return;

      const playerId = `video-player-${GuidGenerator.generate()}`;
      containerRef.current.id = playerId;

      let lastPlayedId: number | undefined;
      // The item last resumed where the buyer left it. Until then its position is not the buyer's
      // and must not overwrite the saved one. Kept per item rather than reset on play, as the player
      // can seek an item before it plays.
      let resumedItem: number | undefined;
      const playlist = initialPlaylist;

      const createdPlayer = await createPlayer(playerId, {
        playlist: playlist.map((video) => ({
          sources: video.sources.map((source) => ({
            file: video.guid == null ? source : source.replace(FAKE_VIDEO_URL_GUID_FOR_OBFUSCATION, video.guid),
          })),
          tracks: video.tracks,
          title: video.title,
          castSourceUrl: video_casting_enabled
            ? Routes.url_redirect_cast_source_path(token, video.external_id)
            : undefined,
        })),
      });

      // Unmounted while the player was being set up: remove it immediately rather than wiring up
      // handlers that would fire against a component that no longer exists.
      if (isCancelled) {
        createdPlayer.remove();
        return;
      }
      playerToRemove = createdPlayer;
      const player = createdPlayer;

      const updateLocalMediaLocation = (position: number, duration: number) => {
        const index = player.getPlaylistIndex();
        const videoFile = playlist[index];
        if (videoFile && resumedItem === index && lastPlayedId === index) {
          const location = isFinishedMediaLocation(position, duration) ? 0 : position;
          if (videoFile.latest_media_location == null) videoFile.latest_media_location = { location };
          else videoFile.latest_media_location.location = location;
        }
      };

      const trackMediaLocation = (position: number) => {
        if (purchase_id != null) {
          const videoFile = playlist[player.getPlaylistIndex()];
          if (!videoFile) return;
          void trackMediaLocationChanged({
            urlRedirectId: url_redirect_id,
            productFileId: videoFile.external_id,
            purchaseId: purchase_id,
            location: persistableMediaLocation(position, videoFile.content_length ?? player.getDuration()),
          });
        }
      };

      const throttledTrackMediaLocation = throttle(trackMediaLocation, LOCATION_TRACK_EVENT_DELAY_MS);
      flushTracking = () => throttledTrackMediaLocation.flush();

      player.on("ready", () => {
        player.playlistItem(index_to_play);
      });

      player.on("seek", (ev) => {
        trackMediaLocation(ev.offset);
        updateLocalMediaLocation(ev.offset, player.getDuration());
      });

      player.on("time", (ev) => {
        throttledTrackMediaLocation(ev.position);
        updateLocalMediaLocation(ev.position, ev.duration);
      });

      player.on("complete", () => {
        throttledTrackMediaLocation.cancel();
        const videoFile = playlist[player.getPlaylistIndex()];
        if (!videoFile) return;
        const length = videoFile.content_length ?? player.getDuration();
        if (length > 0) trackMediaLocation(length);
        updateLocalMediaLocation(player.getDuration(), player.getDuration());
      });

      player.on("play", () => {
        const itemId = player.getPlaylistIndex();
        const videoFile = playlist[itemId];
        if (videoFile !== undefined && lastPlayedId !== itemId) {
          void createConsumptionEvent({
            eventType: "watch",
            urlRedirectId: url_redirect_id,
            productFileId: videoFile.external_id,
            purchaseId: purchase_id,
          });
          lastPlayedId = itemId;
        }
      });

      player.on("mediaReady", () => {
        const index = player.getPlaylistIndex();
        if (resumedItem === index) return;
        const videoFile = playlist[index];
        const saved = videoFile?.latest_media_location?.location;
        if (isResumableMediaLocation(saved, videoFile?.content_length ?? player.getDuration())) {
          player.seek(saved);
        }
        resumedItem = index;
      });
    };

    void setUpPlayer();

    return () => {
      isCancelled = true;
      // Flush rather than cancel. lodash throttle defaults to trailing: true, so before this
      // change a pending position write still fired after the buyer navigated away — cancelling
      // it would silently lose up to LOCATION_TRACK_EVENT_DELAY_MS (10s) of watch progress, and
      // the buyer would resume earlier than where they actually stopped. trackMediaLocationChanged
      // is a plain fetch, so it completes independently of this component.
      flushTracking?.();
      // remove() detaches the player's own event handlers and DOM, which is what stops the
      // "time" handler from continuing to run against an unmounted component.
      playerToRemove?.remove();
    };
  }, []);

  return (
    <>
      {should_show_transcoding_notice ? (
        <TranscodingNoticeModal transcodeOnFirstSale={transcode_on_first_sale} />
      ) : null}
      <div ref={containerRef} className="absolute h-full w-full"></div>
    </>
  );
}

Stream.loggedInUserLayout = true;
export default Stream;
