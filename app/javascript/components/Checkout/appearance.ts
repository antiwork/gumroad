import * as React from "react";

import { getContrastColor, hexToRgb } from "$app/utils/color";
import { hasType, isNumber, isRecord, isString } from "$app/utils/guards";

import { type CheckoutTheme } from "$app/components/Checkout/checkoutTheme";
import { useGlobalEventListener } from "$app/components/useGlobalEventListener";

type Declarations = Record<string, string>;
type Rules = Record<string, Declarations>;

export type StripeAppearance = { theme?: "night"; variables: Declarations; rules: Rules };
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
const PARTS: Declarations = {
  ".AccordionItem": "[data-slot=payment-method]",
  ".Alert": "[data-slot=alert]",
  ".Block": BLOCK,
  ".Button": "[data-slot=button][data-color=primary]",
  ".CheckboxInput": "[data-slot=checkbox]",
  ".CheckboxLabel": "[data-slot=label]:has([data-slot=checkbox])",
  ".Error": ".danger [data-slot=fieldset-description]",
  ".Input": INPUT,
  ".Label": "[data-slot=fieldset-title]",
  ".Page": "[data-slot=checkout-page]",
  ".SecondaryButton": "[data-slot=button]:not([data-color=primary])",
  ".TermsLink": "[data-slot=terms] a",
  ".TermsText": "[data-slot=terms]",
};
const STATES: Declarations = {
  "--checked": ":checked",
  "--invalid": ":is([aria-invalid=true],:has([aria-invalid=true]),.danger *)",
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
// Stripe has no such parts and warns about each one it does not know.
const OUR_PARTS = /^\.(?:Alert|Page|SecondaryButton)\b/u;

// Where a field of ours is built in another way than a field of Stripe's, so that one rule gives both the same look.
const BASE_RULES: Rules = {
  "[data-slot=fieldset-title]": { fontWeight: "var(--font-weight-normal)" },
  "[data-slot=fieldset-title] label": { fontWeight: "inherit" },
  "fieldset:has(>[data-slot=fieldset-description])": { gap: "0" },
  "[data-slot=fieldset-description]": { marginTop: "calc(var(--spacing)*2)" },
  ".danger [data-slot=fieldset-description]": { color: "var(--colorDanger)" },
  ".danger [data-slot=checkbox]": { borderColor: "var(--colorDanger)" },
  "[data-slot=input-group]": { minHeight: "0", paddingBlock: "0.75rem" },
  "[data-slot=input-group-control]": { color: "inherit", font: "inherit", paddingBlock: "0" },
  // The currency before the amount: as high as a line of text, so that every field has one height.
  "[data-slot=input-group]>:has(+[data-slot=input-group-control])": { marginBlock: "-0.5rem" },
  "select[data-slot=select]": { paddingRight: "2.75rem" },
  // What floats over the page: a soft shadow for our hard one.
  ".shadow,.shadow-lg": { boxShadow: "0 0.25rem 1.5rem rgb(0 0 0 / 0.16)" },
  "[data-slot=popover-arrow]": { fill: "var(--color-border)" },
  // No lift under the pointer. The ring of a chosen button is a shadow too and stays.
  "[data-slot=button]:hover": { "--tw-shadow": "0 0 transparent", translate: "none" },
};

// `layout: "compact"` takes the boxes away: the page around is the box.
const COMPACT_RULES: Rules = {
  [BLOCK]: { backgroundColor: "transparent", border: "none", borderRadius: "0" },
  [`${BLOCK}>*`]: { border: "none", padding: "0" },
  "[data-slot=card]": { gap: "var(--gridRowSpacing,1rem)" },
  "[data-slot=cart-item-list]": { display: "grid", gap: "0.75rem" },
  "[data-slot=cart-item-list]>[role=listitem]>section": { padding: "0" },
  "[data-slot=cart-item-list]>[role=listitem]>section+section": { paddingTop: "0.5rem" },
  "[data-slot=cart-item-list] section": { border: "none" },
  // What a bundle contains: a list in the list, with small pictures.
  "[data-slot=cart-item-list] [data-slot=cart-item-list]": { gap: "0.5rem" },
  "[data-slot=cart-item-list] figure": { borderRadius: "calc(var(--radius) / 2)" },
};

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

const isSupported = (key: string, value: unknown) => {
  switch (key) {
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
 * The object has the shape of Stripe's `appearance`, so a site can hand the same one to both. Ours are `layout`,
 * the variable `colorBorder` and the parts `.Page`, `.SecondaryButton` and `.Alert`. It is never raw CSS: whatever
 * is not a known name with a plain value is left out and named in the console.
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
  const rules: Rules = Object.fromEntries(
    Object.entries(isRecord(value.rules) ? value.rules : {}).map(([selectors, declarations]) => {
      const onOurPage = split(selectors).some((selector) => cssSelector(selector) !== null);
      return [selectors, parse(declarations, `rules["${selectors}"]`, (name) => !onOurPage || PROPERTY.test(name))];
    }),
  );
  if (leftOut.length > 0) warn(`these parts of \`appearance\` are not supported: ${leftOut.join(", ")}`);

  const compact = value.layout === "compact";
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
  const root: [string, string][] = [
    ["color-scheme", dark ? "dark" : "light"],
    ["--body-bg", rules[".Page"]?.backgroundColor ?? given.colorBackground ?? (dark ? "#242423" : "#f4f4f0")],
    ["--border-alpha", borderAlpha],
    ["--button-hover-offset", "0rem"],
    ...channels.map(([name, color]): [string, string] => [`--${name}`, hexToRgb(color)]),
    ...Object.entries(variables).map(([name, text]): [string, string] => [`--${name}`, text]),
    ...Object.entries(TOKENS).flatMap(([name, token]): [string, string][] => {
      const text = given[name];
      return text === undefined ? [] : [[token, text]];
    }),
  ];
  const baseRules: Rules = compact ? { ...BASE_RULES, ...COMPACT_RULES } : BASE_RULES;
  const { focusOutline, focusBoxShadow, colorTextPlaceholder = "rgb(var(--color) / var(--gray-3))" } = given;
  const css = [
    `:root{${root.map(([name, text]) => `${name}:${text}`).join(";")}}`,
    ...Object.entries(baseRules).map(([selector, declarations]) => cssRule(selector, declarations)),
    cssRule(`:is(${INPUT},[data-slot=input-group-control])::placeholder`, {
      color: colorTextPlaceholder,
      opacity: "1",
    }),
    cssRule(`${INPUT}:focus-within,:is(a,button,summary,[data-slot=checkbox]):focus-visible`, {
      ...(focusOutline === undefined ? {} : { outline: focusOutline }),
      ...(focusBoxShadow === undefined ? {} : { boxShadow: focusBoxShadow }),
    }),
    ...Object.entries(rules).flatMap(([selectors, declarations]) =>
      split(selectors).map((selector) => cssRule(cssSelector(selector), declarations)),
    ),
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
      variables: stripeVariables,
      rules: Object.fromEntries(
        Object.entries(rules).flatMap(([selectors, declarations]) => {
          const theirs = split(selectors).filter((selector) => !OUR_PARTS.test(selector));
          return theirs.length > 0 ? [[theirs.join(", "), declarations]] : [];
        }),
      ),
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

/**
 * Our styles for Stripe's fields with the given look on top. Stripe writes a rule in the order of its keys, so the
 * given ones come last: a `border` has to stand after our `borderColor`.
 */
export const mergeStripeAppearance = (given: StripeAppearance | null, ours: StripeAppearance): StripeAppearance =>
  given === null
    ? ours
    : {
        ...given,
        variables: { ...ours.variables, ...given.variables },
        rules: {
          ...ours.rules,
          ...Object.fromEntries(
            Object.entries(given.rules).map(([selector, declarations]) => [
              selector,
              {
                ...Object.fromEntries(
                  Object.entries(ours.rules[selector] ?? {}).filter(([name]) => !(name in declarations)),
                ),
                ...declarations,
              },
            ]),
          ),
        },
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
