import { hasType } from "../utils/guards";

import { defineCheckoutElement } from "./checkout";
import {
  isHeightMessage,
  isScrollIntoViewMessage,
  isTranslationsMessage,
  isValidHost,
  onLoad,
  parseProductURL,
  scrollFramePartIntoView,
} from "./utils";

const script = document.querySelector<HTMLScriptElement>("script[src*='/js/gumroad.js']");
const customDomain = script ? new URL(script.src).host : undefined;

const overlay = document.createElement("div");
overlay.className = "fixed inset-0 overflow-scroll bg-backdrop";
overlay.style.display = "none";

const content = document.createElement("div");
content.className = "mx-auto max-w-product-page p-4 lg:px-8 lg:py-16";
overlay.appendChild(content);

const overlayCloseButton = document.createElement("button");
overlayCloseButton.className =
  "fixed right-3 top-3 inline-flex cursor-pointer items-center justify-center rounded border border-white bg-white px-4 py-3 text-black";
overlayCloseButton.innerHTML =
  "<svg xmlns='http://www.w3.org/2000/svg' width='24' height='24' fill='none'><path stroke='currentColor' stroke-linecap='round' stroke-linejoin='round' stroke-width='2' d='M6 18 18 6M6 6l12 12'/></svg>";
overlay.appendChild(overlayCloseButton);

const overlayIframe = document.createElement("iframe");
overlayIframe.className = "w-full rounded-sm border-none";
content.appendChild(overlayIframe);

const progressbar = document.createElement("div");
progressbar.setAttribute("role", "progressbar");
progressbar.className =
  "fixed left-1/2 top-1/2 -translate-x-1/2 -translate-y-1/2 animate-spin bg-(image:--loading-spinner) bg-cover size-20";
progressbar.style.display = "none";

const registerButton = (button: HTMLAnchorElement) => {
  if (!!button.closest("[data-gumroad-ignore='true']") || !!button.closest(".gumroad-product-embed")) return;

  const url = parseProductURL(button.href, customDomain);
  if (!url) return;

  if (button.dataset.gumroadOverlayCheckout === "true") url.searchParams.set("wanted", "true");

  if (url.searchParams.get("wanted") === "true") {
    button.href = url.toString();
  } else {
    url.searchParams.set("overlay", "true");
    button.addEventListener("click", (evt) => {
      evt.preventDefault();
      progressbar.style.display = "";
      overlayIframe.src = url.toString();
    });
  }

  const logo = document.createElement("span");
  logo.className = "logo-full";
  button.appendChild(logo);
};

const registerChildrenButtons = (elt: Element | Document) => elt.querySelectorAll("a").forEach(registerButton);

onLoad(() => {
  const root = document.createElement("div");
  root.style.zIndex = "999999";
  root.style.position = "absolute";
  const shadowRoot = root.attachShadow({ mode: "open" });
  const link = document.createElement("link");
  link.setAttribute("rel", "stylesheet");
  link.setAttribute("href", script?.dataset.stylesUrl ?? "");
  link.setAttribute("crossorigin", "anonymous");
  shadowRoot.appendChild(link);
  const widget = document.createElement("div");
  widget.className = "widget";
  shadowRoot.appendChild(widget);
  widget.appendChild(progressbar);
  widget.appendChild(overlay);
  document.body.appendChild(root);

  registerChildrenButtons(document);
  new MutationObserver((mutationList) => {
    for (const mutation of mutationList) {
      mutation.addedNodes.forEach((addedNode) => {
        if (addedNode instanceof HTMLAnchorElement) registerButton(addedNode);
        else if (addedNode instanceof Element) registerChildrenButtons(addedNode);
      });
    }
  }).observe(document, { subtree: true, childList: true });
});

overlay.addEventListener("click", (evt) => {
  if (evt.target === overlayIframe) return;

  overlay.style.display = "none";
  document.body.style.overflow = "";
});

window.addEventListener("message", (evt) => {
  const url = new URL(evt.origin);

  if (evt.source !== overlayIframe.contentWindow || !isValidHost(url, customDomain)) return;

  if (hasType(evt.data, "loaded")) {
    progressbar.style.display = "none";
    document.body.style.overflow = "hidden";
    overlay.style.display = "";
  } else if (isHeightMessage(evt.data)) {
    overlayIframe.style.height = `${evt.data.height}px`;
  } else if (isScrollIntoViewMessage(evt.data)) {
    scrollFramePartIntoView(overlay, overlayIframe, evt.data);
  } else if (isTranslationsMessage(evt.data)) {
    overlayCloseButton.ariaLabel = evt.data.translations.close || "";
  }
});

defineCheckoutElement(customDomain);
