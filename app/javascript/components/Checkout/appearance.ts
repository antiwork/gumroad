import * as React from "react";

import { getContrastColor, getMutedOpacity, hexToRgb } from "$app/utils/color";
import { hasType, isNumber, isRecord, isString } from "$app/utils/guards";

import { type CheckoutTheme, useCheckoutAppearance } from "$app/components/Checkout/checkoutTheme";
import { useGlobalEventListener } from "$app/components/useGlobalEventListener";

type Declarations = Record<string, string>;
type Rules = Record<string, Declarations>;

export type StripeAppearance = {
  theme?: "night";
  labels?: "floating";
  variables: Declarations;
  rules: Rules;
};
export type CheckoutAppearance = { compact: boolean; css: string; stripe: StripeAppearance; theme: CheckoutTheme };

// Colors, sizes and font names only: a value loads no file and ends no declaration.
const VALUE = /^(?:[\w#%., -]|(?:rgba?|hsla?)\([\d\s%.,/]+\)|var\(--\w+\)|"[\w -]+"|'[\w -]+')+$/u;
const PROPERTY =
  /^(?:color|backgroundColor|(?:border|margin|outline|padding)[A-Za-z]*|font(?:Family|Size|Variant|Weight)|boxShadow|letterSpacing|lineHeight|opacity|text(?:Decoration|Shadow|Transform)|transition)$/u;
// A capital letter inside keeps a variable apart from every CSS variable of our own.
const VARIABLE = /^[a-z]+[A-Z]\w*$/u;
const HEX_COLOR = /^#(?:[\da-f]{3}|[\da-f]{6})$/iu;
// Our styles put a transparency on these, so they need the plain channels of the color.
const HEX_ONLY = ["colorBackground", "colorDanger", "colorPrimary", "colorSuccess", "colorText", "colorWarning"];

const TOKENS: Declarations = {
  borderRadius: "--radius",
  colorBorder: "--color-border",
  colorTextSecondary: "--color-muted",
  fontFamily: "--font-family",
  fontSizeBase: "font-size",
  fontSizeLg: "--text-lg",
  fontSizeSm: "--text-sm",
  fontSizeXl: "--text-xl",
  fontSizeXs: "--text-xs",
  fontWeightBold: "--font-weight-bold",
  fontWeightMedium: "--font-weight-medium",
  fontWeightNormal: "--font-weight-normal",
  spacingUnit: "--spacing",
};

const BLOCK = ":is([data-slot=card],[data-slot=cart-item-list])";
const INPUT = ":is([data-slot=input],[data-slot=input-group],[data-slot=select],[data-slot=textarea])";
const TITLE = "[data-slot=fieldset-title]";
// Marks a title that is too long for the inside of its field, so it stays above.
const TOO_LONG = "data-too-long";
const TITLE_INSIDE = `${TITLE}:not([${TOO_LONG}])`;
// What can hold its title inside: one line to type in or to choose from.
const FIELD = ":is([data-slot=input],[data-slot=input-group],[data-slot=select])";
// Empty and not in use. React keeps the `value` attribute of an input in step.
const RESTING = '[data-slot=input][value=""]:not(:focus,:autofill)';
// A field next to its title, alone or in a box or two.
const beside = (field: string, title = "") => ["", "*>", "*>*>"].map((box) => `${title}+${box}${field}`).join();
const PARTS: Declarations = {
  ".AccordionItem": "[data-slot=payment-method]",
  ".Alert": "[data-slot=alert]",
  ".Block": BLOCK,
  ".Button": "[data-slot=button]:is([data-color=primary],[data-color=accent])",
  ".CheckboxInput": "[data-slot=checkbox]",
  ".CheckboxLabel": "[data-slot=label]:has([data-slot=checkbox])",
  ".Error": ".danger [data-slot=fieldset-description]",
  ".Input": INPUT,
  ".Label": TITLE,
  ".Page": "[data-slot=checkout-page]",
  ".SecondaryButton": "[data-slot=button]:not([data-color=primary],[data-color=accent])",
  ".TermsLink": "[data-slot=terms] a",
  ".TermsText": "[data-slot=terms]",
};
const STATES: Declarations = {
  "--checked": ":checked",
  "--floating": `:not([${TOO_LONG}]):has(${beside(FIELD)}):not(:has(${beside(RESTING)}))`,
  "--invalid": ":is([aria-invalid=true],:has([aria-invalid=true]),.danger *)",
  "--resting": `:not([${TOO_LONG}]):has(${beside(RESTING)})`,
  "--selected": "[aria-checked=true]",
  ":active": ":active",
  ":autofill": ":autofill",
  ":disabled": ":disabled",
  ":focus": ":focus-within",
  ":focus-visible": ":focus-visible",
  ":hover": ":hover",
  "::placeholder": "::placeholder",
  "::selection": "::selection",
};
// Stripe's names for a label inside a field. A label above has neither state.
const LABEL_STATE = /--(?:floating|resting)$/u;
// Stripe has no such parts and warns about each one it does not know.
const OUR_PARTS = /^\.(?:Alert|Page|SecondaryButton)\b/u;

// Where a field of ours is built in another way than a field of Stripe's, so that one rule gives both the same look.
const BASE_RULES: Rules = {
  "[data-slot=fieldset-title]": { fontWeight: "var(--font-weight-normal)" },
  "[data-slot=fieldset-title] label": { fontWeight: "inherit" },
  "fieldset:has(>[data-slot=fieldset-description])": { gap: "0" },
  "[data-slot=fieldset-description]": { marginTop: "calc(var(--spacing)*2)" },
  ".danger [data-slot=fieldset-description]": { color: "var(--colorDanger)" },
  // A look can inset the words of an error to meet the text in a field. A row has no box, so there they start with it.
  ".danger [data-slot=manage-row]+[data-slot=fieldset-description]": { paddingLeft: "0", paddingRight: "0" },
  ".danger [data-slot=checkbox]": { borderColor: "var(--colorDanger)" },
  "[data-slot=input-group]": { minHeight: "0", paddingBlock: "0.75rem" },
  "[data-slot=input-group-control]": { color: "inherit", font: "inherit", paddingBlock: "0" },
  // The currency before the amount: as high as a line of text, so that every field has one height.
  "[data-slot=input-group]>:has(+[data-slot=input-group-control])": { marginBlock: "calc(-0.5rem - 1px)" },
  "select[data-slot=select]": { paddingRight: "2.75rem" },
  // What floats over the page: a soft shadow for our hard one.
  ".shadow,.shadow-lg": { boxShadow: "0 0.25rem 1.5rem rgb(0 0 0 / 0.16)" },
  "[data-slot=popover-arrow]": { fill: "var(--color-border)" },
  // Our pink line for a page on its way: here it is only the cart being saved.
  "#nprogress": { display: "none" },
  // No lift under the pointer. The ring of a chosen button is a shadow too and stays.
  "[data-slot=button]:hover": { "--tw-shadow": "0 0 transparent", translate: "none" },
};

// `layout: "compact"` takes the boxes away: the page around is the box.
const COMPACT_RULES: Rules = {
  [BLOCK]: { backgroundColor: "transparent", border: "none", borderRadius: "0" },
  [`${BLOCK}>*`]: { border: "none", padding: "0" },
  "[data-slot=card]": { gap: "var(--gridRowSpacing,1rem)" },
  "[data-slot=cart-item-list]": { display: "grid", gap: "0.75rem" },
  // The prices, when the only line has said them all.
  "[data-slot=cart-item-list]:has(>:only-child:empty)": { display: "none" },
  "[data-slot=cart-item-list]>[role=listitem]>section": { padding: "0" },
  "[data-slot=cart-item-list]>[role=listitem]>section+section": { paddingTop: "0.5rem" },
  "[data-slot=cart-item-list] section": { border: "none" },
  // What a bundle contains: a list in the list, with small pictures.
  "[data-slot=cart-item-list] [data-slot=cart-item-list]": { gap: "0.5rem" },
  "[data-slot=cart-item-list] figure": { borderRadius: "calc(var(--radius) / 2)" },
  // As heavy as the names and totals on the page below.
  "[data-slot=dialog-title]": { fontWeight: "var(--font-weight-semibold)" },
  // Room for the name of a country in half a phone.
  "select[data-slot=select]": { paddingRight: "1.75rem" },
  "[data-slot=select]+svg": { right: "0.5rem" },
};

// `labels: "floating"`: what the look does not say about a field with its label inside, for Stripe's fields and ours.
const FLOATING_LABELS: Rules = {
  ".Input": { padding: "0.5rem 1rem", lineHeight: "1.375" },
  ".Label--floating": { fontSize: "0.75rem", lineHeight: "1.25", padding: "0", opacity: "0.8" },
  ".Label--resting": { lineHeight: "1.25" },
};
// The title lies over its field and its label moves as Stripe's do: the full size in the middle of an empty field,
// small at the top of one in use. The measures come from `measureLabels`.
const FLOATS = `${TITLE_INSIDE}:has(${beside(FIELD)})`;
const RESTS = `${TITLE_INSIDE}:has(${beside(RESTING)})`;
const FLOATING_RULES: Rules = {
  [`fieldset:has(${beside(FIELD, `>${TITLE_INSIDE}`)})`]: { position: "relative" },
  [FLOATS]: {
    position: "absolute",
    inset: "0 0 auto",
    height: "var(--field-height)",
    margin: "0",
    border: "var(--field-border) solid transparent",
    padding: "0",
    zIndex: "1",
    pointerEvents: "none",
  },
  [`${FLOATS}>*`]: {
    position: "absolute",
    top: "var(--field-top)",
    left: "var(--field-left)",
    display: "block",
    maxWidth: "calc(100% - var(--field-left) - var(--field-right))",
    overflow: "clip visible",
    textOverflow: "ellipsis",
    whiteSpace: "nowrap",
    fontSize: "var(--label-size)",
    transform: "scale(var(--label-scale))",
    transformOrigin: "0 0",
  },
  [`${RESTS}>*`]: { top: "50%", transform: "translateY(-50%)" },
  [beside(`${RESTING}::placeholder`, TITLE_INSIDE)]: { opacity: "0" },
  // Each field is as high as one with a label in it.
  [INPUT]: {
    paddingBlock: "calc(var(--field-top) + var(--label-line)/2) calc(var(--field-bottom) + var(--label-line)/2)",
  },
  [beside(FIELD, TITLE_INSIDE)]: { paddingBlock: "calc(var(--field-top) + var(--label-line)) var(--field-bottom)" },
};
const FLOATING_MOVE = `@media (prefers-reduced-motion:no-preference){${FLOATS}>*{transition:0.5s cubic-bezier(0.19,1,0.22,1);transition-property:top,transform}}`;

const split = (selectors: string) => selectors.split(",").map((selector) => selector.trim());

// Null for a selector that names nothing on our page.
const cssSelector = (selector: string) => {
  const names = selector.match(/^\.[A-Za-z]+|--\w+|::?[a-z-]+/gu) ?? [];
  const parts = names.map((name) => PARTS[name] ?? STATES[name]);
  return names.join("") !== selector || parts.includes(undefined) ? null : parts.join("");
};

// `!important`, because our own classes sit in no layer and a `hover:` one outweighs a single selector.
const cssRule = (selector: string | null, declarations: Declarations) => {
  const lines = Object.entries(declarations).map(
    ([name, value]) => `${name.replace(/[A-Z]/gu, (letter) => `-${letter.toLowerCase()}`)}:${value}!important`,
  );
  return selector === null || lines.length === 0 ? "" : `${selector}{${lines.join(";")}}`;
};

// The given rules on top of ours. A rule counts in the order of its keys, so the given ones come last: a `border` has to
// stand after our `borderColor`.
const mergeRules = (ours: Rules, given: Rules): Rules => ({
  ...ours,
  ...Object.fromEntries(
    Object.entries(given).map(([selector, declarations]) => [
      selector,
      {
        ...Object.fromEntries(Object.entries(ours[selector] ?? {}).filter(([name]) => !(name in declarations))),
        ...declarations,
      },
    ]),
  ),
});

// A `0` without a unit breaks a `calc()`.
const length = (text: string) => (text === "0" ? "0px" : text);

const sides = ({ padding = "0", paddingTop, paddingRight, paddingBottom, paddingLeft }: Declarations) => {
  const [top = "0", right = top, bottom = top, left = right] = padding.split(" ");
  return {
    top: length(paddingTop ?? top),
    right: length(paddingRight ?? right),
    bottom: length(paddingBottom ?? bottom),
    left: length(paddingLeft ?? left),
  };
};

// Both kinds of fields get their size from the same rules: Stripe reads them, ours take these variables.
const measureLabels = ({ fontSizeBase = "16px" }: Declarations, rules: Rules): [string, string][] => {
  const rem = fontSizeBase.endsWith("px") ? parseFloat(fontSizeBase) : 16;
  const find = (part: string) =>
    Object.entries(rules).reduce<Declarations>(
      (found, [selectors, declarations]) => (split(selectors).includes(part) ? { ...found, ...declarations } : found),
      {},
    );
  // How high a line is, as a number of times a length: a plain number multiplies the font size.
  const line = ({ fontSize = "1rem", lineHeight = "" }: Declarations): [number, string] =>
    /\d(?:px|r?em)$/u.test(lineHeight) ? [1, lineHeight] : [parseFloat(lineHeight) || 1.25, fontSize];
  const pixels = ([times, size]: [number, string]) => times * parseFloat(size) * (size.endsWith("em") ? rem : 1);

  const input = find(".Input");
  const field = sides(input);
  const border = (input.borderWidth ?? input.border ?? "1px").split(" ").find((part) => /^[\d.]/u.test(part));
  const floating = find(".Label--floating");
  const resting = find(".Label--resting");
  return [
    ["--field-top", field.top],
    ["--field-right", field.right],
    ["--field-bottom", field.bottom],
    ["--field-left", field.left],
    ["--field-border", length(border ?? "0")],
    [
      "--field-height",
      `calc(${[field.top, "var(--label-line)", line(input).join("*"), field.bottom, "2*var(--field-border)"].join(" + ")})`,
    ],
    ["--label-size", resting.fontSize ?? "1rem"],
    ["--label-line", `calc(${line(floating).join("*")} + ${sides(floating).bottom})`],
    ["--label-scale", String(pixels(line(floating)) / pixels(line(resting)) || 0.75)],
  ];
};

const isSupported = (key: string, value: unknown) => {
  switch (key) {
    case "labels":
      return value === "above" || value === "floating";
    case "layout":
      return value === "compact";
    case "theme":
      return value === "stripe" || value === "night" || value === "flat";
    case "rules":
    case "variables":
      return isRecord(value);
    default:
      return false;
  }
};

const warn = (problem: string) => {
  // eslint-disable-next-line no-console -- for the developer of the page around the checkout
  console.warn(`Gumroad checkout: ${problem}`);
};

/**
 * The look that the page around a framed checkout asks for, or null for our own.
 *
 * The object has the shape of Stripe's `appearance` with its `theme`, `labels`, `variables` and `rules`, so a site can
 * hand the same one to both. Ours are `layout`, the variable `colorBorder` and the parts `.Page`, `.SecondaryButton` and
 * `.Alert`. It is never raw CSS: whatever is not a known name with a plain value is left out and named in the console.
 */
export const parseAppearance = (value: unknown): CheckoutAppearance | null => {
  if (!isRecord(value)) return null;

  const leftOut = Object.entries(value).flatMap(([key, given]) => (isSupported(key, given) ? [] : [key]));
  const parse = (given: unknown, path: string, accepts: (name: string, text: string) => boolean) => {
    const declarations: Declarations = {};
    if (!isRecord(given)) leftOut.push(path);
    for (const [name, raw] of Object.entries(isRecord(given) ? given : {})) {
      const text = isNumber(raw) ? String(raw) : raw;
      if (isString(text) && VALUE.test(text) && accepts(name, text)) declarations[name] = text;
      else leftOut.push(`${path}.${name}`);
    }
    return declarations;
  };
  const given = parse(
    isRecord(value.variables) ? value.variables : {},
    "variables",
    (name, text) => VARIABLE.test(name) && (!HEX_ONLY.includes(name) || HEX_COLOR.test(text)),
  );
  const givenRules: Rules = Object.fromEntries(
    Object.entries(isRecord(value.rules) ? value.rules : {}).map(([selectors, declarations]) => {
      const onOurPage = split(selectors).some((selector) => cssSelector(selector) !== null);
      return [selectors, parse(declarations, `rules["${selectors}"]`, (name) => !onOurPage || PROPERTY.test(name))];
    }),
  );
  if (leftOut.length > 0) warn(`these parts of \`appearance\` are not supported: ${leftOut.join(", ")}`);

  const compact = value.layout === "compact";
  const floating = value.labels === "floating";
  const rules = floating ? mergeRules(FLOATING_LABELS, givenRules) : givenRules;
  const dark = value.theme === "night";
  const borderAlpha = dark ? "0.35" : "1";
  const text = given.colorText ?? (dark ? "#dddddd" : "#000000");
  const accent = given.colorPrimary ?? "#ff90e8";
  const variables = {
    colorBackground: dark ? "#000000" : "#ffffff",
    colorDanger: "#dc341e",
    colorPrimary: text,
    colorSuccess: "#23a094",
    colorText: text,
    colorWarning: "#ffc900",
    ...given,
  };
  const channels: [string, string][] = [
    ["color", text],
    ["contrast-filled", text],
    ["contrast-black", dark ? text : "#ffffff"],
    ["filled", variables.colorBackground],
    ["primary", variables.colorPrimary],
    ["contrast-primary", getContrastColor(variables.colorPrimary)],
    ["accent", accent],
    ["accent-with-text", accent],
    ["contrast-accent", getContrastColor(accent)],
    ["indicator", accent],
    ["danger", variables.colorDanger],
    ["contrast-danger", getContrastColor(variables.colorDanger)],
    ["success", variables.colorSuccess],
    ["contrast-success", getContrastColor(variables.colorSuccess)],
    ["warning", variables.colorWarning],
    ["contrast-warning", getContrastColor(variables.colorWarning)],
  ];
  const pageColor = rules[".Page"]?.backgroundColor ?? given.colorBackground ?? (dark ? "#242423" : "#f4f4f0");
  const muted = (...backgrounds: string[]) =>
    `rgb(${hexToRgb(text)} / ${Math.max(...backgrounds.map((background) => getMutedOpacity(text, background)))})`;
  const root: [string, string][] = [
    ["color-scheme", dark ? "dark" : "light"],
    ["--body-bg", pageColor],
    ["--border-alpha", borderAlpha],
    ["--color-muted", muted(pageColor, variables.colorBackground)],
    ["--button-hover-offset", "0rem"],
    ...channels.map(([name, color]): [string, string] => [`--${name}`, hexToRgb(color)]),
    ...Object.entries(variables).map(([name, text]): [string, string] => [`--${name}`, text]),
    ...Object.entries(TOKENS).flatMap(([name, token]): [string, string][] => {
      const text = given[name];
      return text === undefined ? [] : [[token, text]];
    }),
    ...(floating ? measureLabels(given, rules) : []),
  ];
  const baseRules: Rules = compact ? { ...BASE_RULES, ...COMPACT_RULES } : BASE_RULES;
  // Off, a checkbox or a switch is only its outline, and the border of a look can be too faint to show it.
  const faintBorder = dark || given.colorBorder !== undefined;
  const { focusOutline, focusBoxShadow, colorTextPlaceholder = muted(variables.colorBackground) } = given;
  const css = [
    `:root{${root.map(([name, text]) => `${name}:${text}`).join(";")}}`,
    ...Object.entries(baseRules).map(([selector, declarations]) => cssRule(selector, declarations)),
    cssRule(
      ":where([data-slot=checkbox],[role=switch]):not(:checked)",
      faintBorder ? { borderColor: "var(--color-muted)" } : {},
    ),
    cssRule(`:is(${INPUT},[data-slot=input-group-control])::placeholder`, {
      color: colorTextPlaceholder,
      opacity: "1",
    }),
    cssRule(`${INPUT}:focus-within,:is(a,button,summary,[data-slot=checkbox]):focus-visible`, {
      ...(focusOutline === undefined ? {} : { outline: focusOutline }),
      ...(focusBoxShadow === undefined ? {} : { boxShadow: focusBoxShadow }),
    }),
    ...Object.entries(rules).flatMap(([selectors, declarations]) =>
      split(selectors)
        .filter((selector) => floating || !LABEL_STATE.test(selector))
        .map((selector) => cssRule(cssSelector(selector), declarations)),
    ),
    ...(floating
      ? [
          ...Object.entries(FLOATING_RULES).map(([selector, declarations]) => cssRule(selector, declarations)),
          FLOATING_MOVE,
        ]
      : []),
    // The ground of the page is the ground of the whole frame, and one page stands on it.
    cssRule("[data-slot=checkout-page]", { backgroundColor: "transparent" }),
    cssRule("[data-slot=checkout-page]:not(:last-child)", { paddingBottom: "0" }),
  ];

  const { colorBorder, ...stripeVariables } = given;
  return {
    compact,
    css: css.filter(Boolean).join("\n"),
    stripe: {
      ...(dark ? { theme: "night" as const } : {}),
      ...(floating ? { labels: "floating" as const } : {}),
      variables: stripeVariables,
      rules: Object.entries(rules).reduce<Rules>((theirs, [selectors, declarations]) => {
        const parts = split(selectors).filter((selector) => !OUR_PARTS.test(selector));
        return parts.length > 0 ? mergeRules(theirs, { [parts.join(", ")]: declarations }) : theirs;
      }, {}),
    },
    theme: {
      accent_color: accent,
      indicator_color: accent,
      background_color: variables.colorBackground,
      text_color: text,
      danger_color: variables.colorDanger,
      border_color: colorBorder ?? `rgba(${hexToRgb(text).split(" ").join(", ")}, ${borderAlpha})`,
      font_family: given.fontFamily ?? '"ABC Favorit", sans-serif',
      border_radius: given.borderRadius ?? "4px",
    },
  };
};

/** Our styles for Stripe's fields with the given look on top. */
export const mergeStripeAppearance = (given: StripeAppearance | null, ours: StripeAppearance): StripeAppearance =>
  given === null
    ? ours
    : {
        ...given,
        variables: { ...ours.variables, ...given.variables },
        rules: mergeRules(ours.rules, given.rules),
      };

const appearanceInAddress = () => {
  const given = new URLSearchParams(window.location.hash.slice(1)).get("appearance");
  if (given === null) return null;
  try {
    return parseAppearance(JSON.parse(given));
  } catch {
    warn("`appearance` in the address is not JSON");
    return null;
  }
};

/**
 * The look comes with the address, so the first paint has it, and later in a `{type: "appearance"}` message:
 * a new address would empty the card fields. Only the page around a frame can set it, never a link to our own site.
 */
export const useFrameAppearance = (embedded: boolean) => {
  const framed = embedded && window.parent !== window;
  const [appearance, setAppearance] = React.useState(() => (framed ? appearanceInAddress() : null));
  useGlobalEventListener("message", ({ source, data }) => {
    if (framed && source === window.parent && hasType(data, "appearance"))
      setAppearance(parseAppearance(data.appearance));
  });
  return appearance;
};

/**
 * With `labels: "floating"`, a title that a seller wrote can be longer than its field. Inside it would be cut, so it
 * stands above, as without floating labels. Needs the title in a label next to its field.
 */
export const useTitleAboveWhenTooLong = (text: string) => {
  const ref = React.useRef<HTMLLegendElement>(null);
  const appearance = useCheckoutAppearance();
  const floating = appearance?.stripe.labels === "floating";

  React.useLayoutEffect(() => {
    const title = ref.current;
    const label = title?.firstElementChild;
    const field = title?.nextElementSibling;
    if (!floating || !title || !label || !field) return;

    const measure = () => {
      // Only a title inside its field is on one line and shows whether it fits.
      title.removeAttribute(TOO_LONG);
      title.toggleAttribute(TOO_LONG, label.scrollWidth > label.clientWidth);
    };
    measure();
    void document.fonts.ready.then(measure);
    // A field has the same size under both titles, so this never starts itself.
    const observer = new ResizeObserver(measure);
    observer.observe(field);
    return () => {
      observer.disconnect();
      title.removeAttribute(TOO_LONG);
    };
  }, [text, appearance]);

  return ref;
};
