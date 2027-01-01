import { useLayoutEffect, useRef } from "react";
import { View } from "react-native";
import type { WebViewMessageEvent, WebViewProps } from "react-native-webview";

// HTML from a seller gets an origin of its own, so its scripts cannot act for the person who is signed in.
const framedHtml = (html: string, script: string) => ({
  sandbox: "allow-downloads allow-popups allow-popups-to-escape-sandbox allow-scripts",
  srcDoc: `${html}<base target="_blank"><script>
    window.ReactNativeWebView = { postMessage: (data) => parent.postMessage(data, "*") };
    ${script}
  </script>`,
});

export const WebView = ({ source, style, injectedJavaScript = "", onMessage }: WebViewProps) => {
  const frameRef = useRef<HTMLIFrameElement>(null);

  useLayoutEffect(() => {
    const passOn = (event: MessageEvent) => {
      if (event.source !== frameRef.current?.contentWindow) return;
      onMessage?.({ nativeEvent: { data: event.data } } as WebViewMessageEvent);
    };
    window.addEventListener("message", passOn);
    return () => window.removeEventListener("message", passOn);
  }, [onMessage]);

  return (
    <View style={style}>
      <iframe
        ref={frameRef}
        style={{ border: 0, flex: 1 }}
        {...(source && "html" in source ? framedHtml(source.html, injectedJavaScript) : { src: source?.uri })}
      />
    </View>
  );
};

export default WebView;
