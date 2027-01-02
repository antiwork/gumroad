import { LineIcon } from "@/components/icon";
import { fetchPurchaseDetail, useInstallment, usePurchase } from "@/components/library/use-purchases";
import { ListMessage } from "@/components/list-message";
import { MiniAudioPlayer } from "@/components/mini-audio-player";
import { StyledImage } from "@/components/styled";
import { Button } from "@/components/ui/button";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { Screen } from "@/components/ui/screen";
import { Text } from "@/components/ui/text";
import { useAudioPlayerSync } from "@/components/use-audio-player-sync";
import { assertDefined } from "@/lib/assert";
import { useAuth } from "@/lib/auth-context";
import { productFileDownloadUrl } from "@/lib/download-url";
import { cacheFileDestination, downloadFileWithRetry, FileUnavailableError } from "@/lib/file-utils";
import { safeOpenURL } from "@/lib/open-url";
import { isNotFoundError } from "@/lib/request";
import * as Sentry from "@sentry/react-native";
import { File } from "expo-file-system";
import { Stack, useLocalSearchParams, useRouter } from "expo-router";
import { shareFile } from "@/lib/share";
import { Asset } from "expo-asset";
import { useCallback, useEffect, useRef, useState } from "react";
import { Alert, Pressable, ScrollView, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { WebView as BaseWebView } from "react-native-webview";
import { useCSSVariable } from "uniwind";

const formatDate = (dateString: string) => {
  const date = new Date(dateString);
  return date.toLocaleDateString("en-US", { year: "numeric", month: "long", day: "numeric" });
};

const audioExtensions = ["mp3", "m4a", "aac", "wav", "ogg", "flac"];
const videoExtensions = ["mp4", "m4v"];
const pdfExtensions = ["pdf"];

const getFileExtension = (name: string) => name.split(/\.(?=[^.]+$)/)[1]?.toLowerCase();

const isAudioFile = (file: { name: string; filegroup?: string }) => {
  const ext = getFileExtension(file.name);
  return file.filegroup === "audio" || (ext != null && audioExtensions.includes(ext));
};

const isVideoFile = (file: { name: string; filegroup?: string; streaming_url?: string }) => {
  const ext = getFileExtension(file.name);
  return file.filegroup === "video" || (ext != null && videoExtensions.includes(ext)) || !!file.streaming_url;
};

const isPdfFile = (file: { name: string }) => {
  const ext = getFileExtension(file.name);
  return ext != null && pdfExtensions.includes(ext);
};

type FileMediaType = "audio" | "video" | "pdf" | "other";

const getMediaType = (file: { name: string; filegroup?: string; streaming_url?: string }): FileMediaType => {
  if (isAudioFile(file)) return "audio";
  if (isVideoFile(file)) return "video";
  if (isPdfFile(file)) return "pdf";
  return "other";
};

const fileIconName = (mediaType: FileMediaType) => {
  switch (mediaType) {
    case "audio":
      return "music";
    case "video":
      return "play";
    case "pdf":
      return "file";
    default:
      return "file";
  }
};

const fontDataPromise = Promise.all(
  [
    { module: require("@/assets/fonts/ABCFavorit-Regular-custom.ttf"), weight: 400, style: "normal" },
    { module: require("@/assets/fonts/ABCFavorit-Bold-custom.ttf"), weight: 700, style: "normal" },
    { module: require("@/assets/fonts/ABCFavorit-RegularItalic-custom.ttf"), weight: 400, style: "italic" },
    { module: require("@/assets/fonts/ABCFavorit-BoldItalic-custom.ttf"), weight: 700, style: "italic" },
  ].map(async ({ module, weight, style }) => {
    const asset = Asset.fromModule(module);
    await asset.downloadAsync();
    if (!asset.localUri) throw new Error("Failed to load font asset");
    const file = new File(asset.localUri);
    return { weight, style, base64: await file.base64() };
  }),
);

export default function PostScreen() {
  const { id, purchaseId, subscriptionId, followerId } = useLocalSearchParams<{
    id: string;
    purchaseId?: string;
    subscriptionId?: string;
    followerId?: string;
  }>();
  const router = useRouter();
  const { data: post, error, refetch } = useInstallment(id, { purchaseId, subscriptionId, followerId });
  const purchase = usePurchase(post?.url_redirect_external_id);
  const { accessToken } = useAuth();
  const webViewRef = useRef<BaseWebView<undefined>>(null);
  const { playAudio, pauseAudio, activeResourceId, isPlaying } = useAudioPlayerSync(webViewRef);
  const { bottom } = useSafeAreaInsets();
  const [bodyHeight, setBodyHeight] = useState(0);
  const [downloadingFileId, setDownloadingFileId] = useState<string | null>(null);
  const [fontFaces, setFontFaces] = useState("");

  const [foreground, background, fontFamily] = useCSSVariable([
    "--color-foreground",
    "--color-background",
    "--font-sans",
  ]);

  useEffect(() => {
    fontDataPromise
      .then((fonts) =>
        setFontFaces(
          fonts
            .map(
              (f) =>
                `@font-face { font-family: '${fontFamily}'; src: url(data:font/ttf;base64,${f.base64}) format('truetype'); font-weight: ${f.weight}; font-style: ${f.style}; }`,
            )
            .join("\n"),
        ),
      )
      .catch(Sentry.captureException);
  }, [fontFamily]);

  const htmlContent = post?.message
    ? `<!DOCTYPE html>
<html><head><meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
<style>
  ${fontFaces}
  * { margin: 0; padding: 0; box-sizing: border-box; }
  body { font-family: '${fontFamily}', system-ui, sans-serif; font-size: 16px; line-height: 1.6; color: ${foreground}; background: ${background}; padding: 0; overflow-wrap: break-word; word-wrap: break-word; }
  img { max-width: 100%; height: auto; }
  a { color: ${foreground}; }
  p { margin-bottom: 12px; }
  h1, h2, h3, h4, h5, h6 { margin-bottom: 8px; margin-top: 16px; }
</style></head>
<body>${post.message}</body></html>`
    : null;

  const handleHeightMessage = useCallback((event: { nativeEvent: { data: string } }) => {
    const height = Number(event.nativeEvent.data);
    if (!isNaN(height)) setBodyHeight(height);
  }, []);

  const handleFileDownload = async (fileId: string) => {
    try {
      setDownloadingFileId(fileId);
      if (!post?.url_redirect_external_id || !purchase?.url_redirect_token)
        throw new Error("Missing URL redirect token");
      const file = post.files_data?.find((f) => f.id === fileId);
      if (!file) throw new Error("File metadata not found");
      const urlRedirectExternalId = post.url_redirect_external_id;
      const downloadedFile = await downloadFileWithRetry(
        productFileDownloadUrl(purchase.url_redirect_token, fileId),
        cacheFileDestination(fileId, file.name),
        {
          // A stale url_redirect token 404s; refetching the purchase yields a current one.
          refreshUrl: async () => {
            const detail = await fetchPurchaseDetail(urlRedirectExternalId, assertDefined(accessToken));
            return productFileDownloadUrl(detail.product.url_redirect_token, fileId);
          },
        },
      );
      await shareFile(downloadedFile.uri);
    } catch (error) {
      if (!(error instanceof FileUnavailableError)) Sentry.captureException(error);
      Alert.alert("Download Failed", error instanceof Error ? error.message : "Failed to download file");
    } finally {
      setDownloadingFileId(null);
    }
  };

  const handleAudioPress = async (fileId: string) => {
    try {
      if (activeResourceId === fileId && isPlaying) {
        await pauseAudio();
        return;
      }
      if (!post?.url_redirect_external_id || !purchase?.url_redirect_token) return;
      const allAudioFiles = post.files_data?.filter(isAudioFile) ?? [];
      const tracks = allAudioFiles.map((f) => ({
        uri: productFileDownloadUrl(purchase.url_redirect_token, f.id),
        resourceId: f.id,
        title: f.name ?? post.name,
        urlRedirectId: post.url_redirect_external_id,
        purchaseId: purchase.purchase_id,
        resumeAt: f.latest_media_location?.location,
        contentLength: f.content_length,
      }));
      const file = allAudioFiles.find((f) => f.id === fileId);
      await playAudio({
        resourceId: fileId,
        resumeAt: file?.latest_media_location?.location,
        artist: post.creator_name,
        artistUrl: post.creator_profile_url,
        artwork: purchase.thumbnail_url,
        tracks,
      });
    } catch (error) {
      Sentry.captureException(error);
    }
  };

  const handleVideoPress = (fileId: string) => {
    if (!post?.url_redirect_external_id || !purchase?.url_redirect_token) return;
    const file = post.files_data?.find((f) => f.id === fileId);
    router.push({
      pathname: "/video-player",
      params: {
        uri: productFileDownloadUrl(purchase.url_redirect_token, fileId),
        streamingUrl: file?.streaming_url,
        title: post.name,
        urlRedirectId: post.url_redirect_external_id,
        productFileId: fileId,
        purchaseId: purchase.purchase_id,
        initialPosition: file?.latest_media_location?.location ?? undefined,
        contentLength: file?.content_length,
      },
    });
  };

  const handlePdfPress = (fileId: string) => {
    if (!post?.url_redirect_external_id || !purchase?.url_redirect_token) return;
    const file = post.files_data?.find((f) => f.id === fileId);
    router.push({
      pathname: "/pdf-viewer",
      params: {
        uri: productFileDownloadUrl(purchase.url_redirect_token, fileId),
        title: post.name,
        fileName: file?.name,
        urlRedirectId: post.url_redirect_external_id,
        productFileId: fileId,
        purchaseId: purchase.purchase_id,
        initialPage: file?.latest_media_location?.location ?? undefined,
      },
    });
  };

  const handleCreatorPress = () => {
    if (post?.creator_profile_url) safeOpenURL(post.creator_profile_url);
  };

  const handleCtaPress = () => {
    if (post?.call_to_action_url) safeOpenURL(post.call_to_action_url);
  };

  if (!post) {
    return (
      <Screen className="bg-background">
        <Stack.Screen options={{ title: "" }} />
        {isNotFoundError(error) ? (
          <ListMessage
            className="flex-1 justify-center"
            title="This post isn't available"
            description="The seller may have removed it, or this Gumroad account may not have access."
          />
        ) : error ? (
          <ListMessage
            className="flex-1 justify-center"
            title="This post didn't load"
            description="Check your connection and try again."
            action={{ label: "Try again", onPress: () => void refetch() }}
          />
        ) : (
          <View className="flex-1 items-center justify-center">
            <LoadingSpinner size="large" />
          </View>
        )}
      </Screen>
    );
  }

  return (
    <Screen className="bg-background">
      <Stack.Screen options={{ title: "" }} />
      <ScrollView
        className="flex-1"
        contentContainerStyle={{ paddingBottom: post.files_data?.length ? bottom : bottom + 16 }}
      >
        <View className="gap-4 px-4 pt-4">
          <Text accessibilityRole="header" className="text-2xl font-bold">
            {post.name}
          </Text>
          <Pressable
            accessibilityRole="button"
            className="flex-row items-center gap-3 active:opacity-60"
            onPress={handleCreatorPress}
          >
            {post.creator_profile_picture_url ? (
              <StyledImage
                source={{ uri: post.creator_profile_picture_url }}
                className="size-8 rounded-full bg-secondary"
              />
            ) : null}
            <View className="flex-1 gap-0.5">
              <Text className="text-sm font-bold">{post.creator_name}</Text>
              <Text className="text-sm text-muted">{formatDate(post.published_at)}</Text>
            </View>
          </Pressable>

          {htmlContent && (
            <View style={{ height: bodyHeight }}>
              <BaseWebView
                // react-native-webview@14 types the component as a plain FunctionComponent, so its
                // imperative ref is missing from the types even though the runtime provides it.
                ref={webViewRef as unknown as never}
                source={{ html: htmlContent }}
                // Stretch to the padded content box: a width derived from the window would run under
                // the rail once Screen insets the content.
                style={{ height: bodyHeight, backgroundColor: "transparent" }}
                scrollEnabled={false}
                showsVerticalScrollIndicator={false}
                allowsInlineMediaPlayback
                allowsFullscreenVideo
                onMessage={handleHeightMessage}
                injectedJavaScript={`
                  const sendHeight = () => window.ReactNativeWebView.postMessage(String(document.body.scrollHeight));
                  sendHeight();
                  new MutationObserver(sendHeight).observe(document.body, { childList: true, subtree: true });
                  new ResizeObserver(sendHeight).observe(document.body);
                  true;
                `}
              />
            </View>
          )}

          {post.call_to_action_text && post.call_to_action_url && (
            <Button variant="primary" onPress={handleCtaPress}>
              <Text>{post.call_to_action_text}</Text>
            </Button>
          )}
        </View>

        {post.files_data && post.files_data.length > 0 && (
          <View>
            {post.files_data.map((file, index) => {
              const [fileName, extension] = file.name.split(/\.(?=[^.]+$)/);
              const mediaType = getMediaType(file);
              return (
                <View key={file.id} className="gap-4 p-4">
                  {index > 0 ? <View className="absolute top-0 right-4 left-13 h-px bg-separator" /> : null}
                  <View className="flex-row items-center gap-3">
                    <LineIcon name={fileIconName(mediaType)} size={24} className="text-foreground" />
                    <View className="min-w-0 flex-1 gap-0.5">
                      <Text numberOfLines={1}>{fileName}</Text>
                      {extension ? <Text className="text-sm text-muted">{extension.toUpperCase()}</Text> : null}
                    </View>
                  </View>
                  <View className="flex-row gap-2 self-end">
                    <Button
                      size="sm"
                      onPress={() => handleFileDownload(file.id)}
                      disabled={!purchase || downloadingFileId === file.id}
                    >
                      {downloadingFileId === file.id ? <LoadingSpinner size="small" /> : <Text>Download</Text>}
                    </Button>
                    {mediaType === "audio" && (
                      <Button size="sm" onPress={() => handleAudioPress(file.id)} disabled={!purchase}>
                        <Text>{activeResourceId === file.id && isPlaying ? "Pause" : "Play"}</Text>
                      </Button>
                    )}
                    {mediaType === "video" && (
                      <Button size="sm" onPress={() => handleVideoPress(file.id)} disabled={!purchase}>
                        <Text>Watch</Text>
                      </Button>
                    )}
                    {mediaType === "pdf" && (
                      <Button size="sm" onPress={() => handlePdfPress(file.id)} disabled={!purchase}>
                        <Text>Read</Text>
                      </Button>
                    )}
                  </View>
                </View>
              );
            })}
          </View>
        )}
      </ScrollView>
      <MiniAudioPlayer bottomInset={bottom} />
    </Screen>
  );
}
