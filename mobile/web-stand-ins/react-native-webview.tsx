import { useLayoutEffect, useRef } from "react";
import { View } from "react-native";
import type { WebViewMessageEvent, WebViewProps } from "react-native-webview";
import type { WebViewNavigationEvent } from "react-native-webview/lib/WebViewTypes";

// HTML from a seller gets an origin of its own, so its scripts cannot act for the person who is signed in.
// It also gets the bridge to the app. A page of gumroad.com does not: it would hand each click on a file to the
// app, whose PDF reader and audio player are still empty on the web.
const framedHtml = (html: string, script: string) => ({
  sandbox: "allow-downloads allow-popups allow-popups-to-escape-sandbox allow-scripts",
  srcDoc: `${html}<base target="_blank"><script>
    window.ReactNativeWebView = { postMessage: (data) => parent.postMessage(data, "*") };
    ${script}
  </script>`,
});

export const WebView = ({ source, style, injectedJavaScript = "", onMessage, onLoad }: WebViewProps) => {
  const frameRef = useRef<HTMLIFrameElement>(null);

  useLayoutEffect(() => {
    const passOn = (event: MessageEvent) => {
      if (event.source !== frameRef.current?.contentWindow) return;
      onMessage?.({ nativeEvent: { data: event.data } } as WebViewMessageEvent);
    };
    window.addEventListener("message", passOn);
    return () => window.removeEventListener("message", passOn);
  }, [onMessage]);

  const passOnLoad = () => {
    const url = source && "uri" in source ? source.uri : "about:srcdoc";
    onLoad?.({ nativeEvent: { url } } as WebViewNavigationEvent);
  };

  return (
    <View style={style}>
      <iframe
        ref={frameRef}
        style={{ border: 0, flex: 1 }}
        onLoad={passOnLoad}
        {...(source && "html" in source ? framedHtml(source.html, injectedJavaScript) : { src: source?.uri })}
      />
    </View>
  );
};

export default WebView;
