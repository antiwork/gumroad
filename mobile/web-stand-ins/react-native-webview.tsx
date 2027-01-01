import { useLayoutEffect, useRef } from "react";
import { View } from "react-native";
import type { WebViewMessageEvent, WebViewProps } from "react-native-webview";
import type { WebViewNavigationEvent } from "react-native-webview/lib/WebViewTypes";

// The phone gives every page this bridge, so a page that calls postMessage reaches onMessage here too.
const BRIDGE = `window.ReactNativeWebView = { postMessage: (data) => parent.postMessage(data, "*") };`;

// HTML from a seller gets an origin of its own, so its scripts cannot act for the person who is signed in.
const framedHtml = (html: string, script: string) => ({
  sandbox: "allow-downloads allow-popups allow-popups-to-escape-sandbox allow-scripts",
  srcDoc: `${html}<base target="_blank"><script>
    ${BRIDGE}
    ${script}
  </script>`,
});

// A page of gumroad.com shares this origin, so the bridge and the injected script go in once it has loaded.
const reachInto = (frame: HTMLIFrameElement | null, script: string) => {
  const page = frame?.contentWindow as (Window & { eval: (code: string) => void }) | null;
  if (!page) return;
  try {
    page.eval(script ? `${BRIDGE}\n${script}` : BRIDGE);
  } catch {
    // A page of another origin cannot be reached, and its own links and scripts keep working.
  }
};

export const WebView = ({ source, style, injectedJavaScript = "", onMessage, onLoad, onLoadEnd }: WebViewProps) => {
  const frameRef = useRef<HTMLIFrameElement>(null);

  useLayoutEffect(() => {
    const passOn = (event: MessageEvent) => {
      if (event.source !== frameRef.current?.contentWindow) return;
      onMessage?.({ nativeEvent: { data: event.data } } as WebViewMessageEvent);
    };
    window.addEventListener("message", passOn);
    return () => window.removeEventListener("message", passOn);
  }, [onMessage]);

  const loaded = () => {
    reachInto(frameRef.current, injectedJavaScript);
    const url = source && "uri" in source ? (source.uri ?? "") : "about:srcdoc";
    const event = { nativeEvent: { url } } as WebViewNavigationEvent;
    onLoad?.(event);
    onLoadEnd?.(event);
  };

  return (
    <View style={style}>
      <iframe
        ref={frameRef}
        style={{ border: 0, flex: 1 }}
        onLoad={loaded}
        {...(source && "html" in source ? framedHtml(source.html, injectedJavaScript) : { src: source?.uri })}
      />
    </View>
  );
};

export default WebView;
