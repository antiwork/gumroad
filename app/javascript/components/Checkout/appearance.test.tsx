// @vitest-environment happy-dom
import { act, cleanup, render, renderHook, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { hexToRgb } from "$app/utils/color";

import { Button } from "$app/components/Button";
import { CartItemList } from "$app/components/CartItemList";
import { mergeStripeAppearance, parseAppearance, useFrameAppearance } from "$app/components/Checkout/appearance";
import { getCheckoutThemeColors } from "$app/components/Checkout/checkoutTheme";
import { ManageRow } from "$app/components/Checkout/ManageRow";
import { Alert } from "$app/components/ui/Alert";
import { Card } from "$app/components/ui/Card";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { InputGroup } from "$app/components/ui/InputGroup";
import { Label } from "$app/components/ui/Label";
import { Select } from "$app/components/ui/Select";
import { Switch } from "$app/components/ui/Switch";
import { Textarea } from "$app/components/ui/Textarea";
import { RecaptchaDisclosure } from "$app/components/useRecaptcha";

const warn = vi.fn();
beforeEach(() => {
  warn.mockReset();
  vi.spyOn(console, "warn").mockImplementation(warn);
});
afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
});

const parsed = (value: unknown) => {
  const appearance = parseAppearance(value);
  if (!appearance) throw new Error("Expected an appearance");
  return appearance;
};

// The real parts of the checkout, each under the name that a test calls it by.
const Page = () => (
  <main data-slot="checkout-page" title="page">
    <CartItemList title="cart">Coffee</CartItemList>
    <Card title="card" />
    <Fieldset state="danger">
      <FieldsetTitle title="label">Email</FieldsetTitle>
      <Input title="wrong input" aria-invalid />
      <FieldsetDescription title="error">Enter a valid email address.</FieldsetDescription>
    </Fieldset>
    <Fieldset>
      <InputGroup title="amount">
        <Input title="inside the amount" />
      </InputGroup>
      <Input title="input" />
      <Select title="select" />
      <Textarea title="textarea" />
      <FieldsetDescription title="hint">The receipt goes there.</FieldsetDescription>
      <Label title="checkbox label">
        <Checkbox title="checkbox" defaultChecked />
      </Label>
      <Label title="other label">City</Label>
    </Fieldset>
    <Button color="primary" title="pay" />
    <Button color="accent" title="view content" />
    <Button title="apply" />
    <button data-slot="payment-method" role="radio" aria-checked title="paypal" />
    <Alert title="alert">Your card was declined.</Alert>
    <RecaptchaDisclosure />
  </main>
);

const dressedBy = (selector: string) => {
  render(
    <>
      <style>{parsed({ rules: { [selector]: { opacity: "0.123" } } }).css}</style>
      <Page />
    </>,
  );
  return [...document.querySelectorAll("main, main *")]
    .filter((element) => getComputedStyle(element).opacity === "0.123")
    .map((element) => element.getAttribute("title") ?? element.textContent);
};

describe("the parts of the checkout that a rule can name", () => {
  it.each([
    [".Page", ["page"]],
    [".Block", ["cart", "card"]],
    [".Label", ["label"]],
    [".Input", ["wrong input", "amount", "input", "select", "textarea"]],
    [".Input--invalid", ["wrong input"]],
    [".Error", ["error"]],
    [".CheckboxInput", ["checkbox"]],
    [".CheckboxInput--checked", ["checkbox"]],
    [".CheckboxLabel", ["checkbox label"]],
    [".Button", ["pay", "view content"]],
    [".SecondaryButton", ["apply"]],
    [".AccordionItem", ["paypal"]],
    [".AccordionItem--selected", ["paypal"]],
    [".Alert", ["alert"]],
    [".TermsLink", ["Privacy Policy", "Terms of Service"]],
    [".Alert, .Tab, .Label", ["label", "alert"]],
    [".Tab", []],
    [".Button > div", []],
  ])("%s", (selector, elements) => {
    expect(dressedBy(selector)).toEqual(elements);
  });
});

describe("the look that a page around the checkout gives", () => {
  it("dresses the page, our card field and Stripe's fields alike", () => {
    const { css, stripe, theme } = parsed({
      variables: {
        colorBackground: "#1c1c1f",
        colorBorder: "#2c2c31",
        colorDanger: "#ff7a6e",
        colorPrimary: "#f5f5f7",
        colorText: "#eeeeee",
        colorTextSecondary: "#a6a6af",
        fontFamily: "Inter, sans-serif",
        borderRadius: "12px",
      },
    });

    render(<style>{css}</style>);
    const page = getComputedStyle(document.documentElement);
    expect(
      ["--body-bg", "--filled", "--color", "--primary", "--contrast-primary", "--danger"].map((name) =>
        page.getPropertyValue(name),
      ),
    ).toEqual(["#1c1c1f", "28 28 31", "238 238 238", "245 245 247", "0 0 0", "255 122 110"]);
    expect(
      ["--color-border", "--color-muted", "--font-family", "--radius"].map((name) => page.getPropertyValue(name)),
    ).toEqual(["#2c2c31", "#a6a6af", "Inter, sans-serif", "12px"]);
    expect(theme).toEqual({
      accent_color: "#f5f5f7",
      indicator_color: "#f5f5f7",
      background_color: "#1c1c1f",
      text_color: "#eeeeee",
      danger_color: "#ff7a6e",
      border_color: "#2c2c31",
      font_family: "Inter, sans-serif",
      border_radius: "12px",
    });
    expect(stripe).toEqual({
      variables: {
        colorBackground: "#1c1c1f",
        colorDanger: "#ff7a6e",
        colorPrimary: "#f5f5f7",
        colorText: "#eeeeee",
        colorTextSecondary: "#a6a6af",
        fontFamily: "Inter, sans-serif",
        borderRadius: "12px",
      },
      rules: {},
    });
    expect(warn).not.toHaveBeenCalled();
  });

  it.each([
    [{}, "light", "0 0 0", "255 255 255", undefined],
    [{ theme: "stripe" }, "light", "0 0 0", "255 255 255", undefined],
    [{ theme: "flat" }, "light", "0 0 0", "255 255 255", undefined],
    [{ theme: "night" }, "dark", "221 221 221", "0 0 0", "night"],
  ])("%j is %s", (given, scheme, text, background, stripeTheme) => {
    const { css, stripe, theme } = parsed(given);

    render(<style>{css}</style>);
    const page = getComputedStyle(document.documentElement);
    expect(css).toContain(`color-scheme:${scheme};`);
    expect(page.getPropertyValue("--color")).toBe(text);
    expect(page.getPropertyValue("--filled")).toBe(background);
    expect([theme.text_color, theme.background_color].map(hexToRgb)).toEqual([text, background]);
    expect(stripe.theme).toBe(stripeTheme);
    expect(warn).not.toHaveBeenCalled();
  });

  it("has one ground for all pages in the frame, without a gap between them", () => {
    const { css } = parsed({
      variables: { colorBackground: "#ffffff" },
      rules: { ".Page": { backgroundColor: "#f2f2f5", paddingBottom: "20px" } },
    });

    render(
      <>
        <style>{css}</style>
        <Page />
        <Page />
      </>,
    );
    expect(getComputedStyle(document.documentElement).getPropertyValue("--body-bg")).toBe("#f2f2f5");
    expect(
      screen.getAllByTitle("page").map((page) => {
        const { backgroundColor, paddingBottom } = getComputedStyle(page);
        return [backgroundColor, paddingBottom];
      }),
    ).toEqual([
      ["transparent", "0px"],
      ["transparent", "20px"],
    ]);
  });

  it("puts the rules of the page over ours", () => {
    const { css } = parsed({
      variables: { colorDanger: "#ff0000" },
      rules: { ".Error": { color: "#00ff00" }, ".Block": { borderRadius: "3px" } },
      layout: "compact",
    });

    render(
      <>
        <style>{css}</style>
        <Page />
      </>,
    );
    expect(getComputedStyle(screen.getByTitle("error")).color).toBe("#00ff00");
    expect(getComputedStyle(screen.getByTitle("card")).borderRadius).toBe("3px");
  });

  it("keeps a wrong checkbox red when the page gives its checkboxes a border", () => {
    const { css } = parsed({
      variables: { colorDanger: "#d22b2b" },
      rules: { ".CheckboxInput": { borderColor: "#e4e4e9" } },
    });

    render(
      <>
        <style>{css}</style>
        <Fieldset state="danger">
          <Checkbox title="wrong" />
        </Fieldset>
        <Fieldset>
          <Checkbox title="right" />
        </Fieldset>
      </>,
    );
    expect(["wrong", "right"].map((title) => getComputedStyle(screen.getByTitle(title)).borderColor)).toEqual([
      "#d22b2b",
      "#e4e4e9",
    ]);
  });

  it("starts the words under a row where the row does, however far the page insets those under a field", () => {
    const { css } = parsed({ rules: { ".Error": { paddingLeft: "16px" } } });

    render(
      <>
        <style>{css}</style>
        <Fieldset state="danger">
          <Input aria-invalid />
          <FieldsetDescription title="under a field">Enter a valid email address.</FieldsetDescription>
        </Fieldset>
        <Fieldset state="danger">
          <ManageRow title="Visa •••• 4242" detail="Expires 12/30">
            <Button>Change card</Button>
          </ManageRow>
          <FieldsetDescription title="under a row">Your card was declined.</FieldsetDescription>
        </Fieldset>
      </>,
    );
    expect(
      ["under a field", "under a row"].map((title) => getComputedStyle(screen.getByTitle(title)).paddingLeft),
    ).toEqual(["16px", "0px"]);
  });

  it("outlines a checkbox and a switch that are off in the muted color where the border is faint", () => {
    const muted = "#62626a";
    const borders = (given: { theme?: string; variables?: object; rules?: object }) => {
      const variables = { colorTextSecondary: "#62626a", ...given.variables };
      render(
        <>
          <style>{`input{border-color:black}${parsed({ ...given, variables }).css}`}</style>
          <Checkbox title="box" />
          <Checkbox title="ticked box" defaultChecked />
          <Switch title="switch" />
          <Switch title="switch that is on" defaultChecked />
        </>,
      );
      const colors = ["box", "ticked box", "switch", "switch that is on"].map(
        (title) => getComputedStyle(screen.getByTitle(title)).borderColor,
      );
      cleanup();
      return colors;
    };

    expect(borders({})).toEqual(["black", "black", "black", "black"]);
    expect(borders({ variables: { colorBorder: "#e4e4e9" } })).toEqual([muted, "black", muted, "black"]);
    expect(borders({ theme: "night" })).toEqual([muted, "black", muted, "black"]);
    expect(borders({ theme: "night", rules: { ".CheckboxInput": { borderColor: "#ff0000" } } })[0]).toBe("#ff0000");
  });

  it("takes the boxes away only in the compact layout", () => {
    const background = (given: object) => {
      render(
        <>
          <style>{parsed({ ...given, rules: { ".Block": { color: "#123456" } } }).css}</style>
          <Page />
        </>,
      );
      const card = getComputedStyle(screen.getByTitle("card")).backgroundColor;
      cleanup();
      return card;
    };

    expect(parsed({ layout: "compact" }).compact).toBe(true);
    expect(background({ layout: "compact" })).toBe("transparent");
    expect(parsed({}).compact).toBe(false);
    expect(background({})).not.toBe("transparent");
  });

  it("takes a list of prices away in the compact layout when none is left in it", () => {
    const display = (given: object) => {
      render(
        <>
          <style>{parsed(given).css}</style>
          <CartItemList title="none left">
            <div />
          </CartItemList>
          <CartItemList title="a tax">
            <div>
              <p>Sales tax</p>
            </div>
          </CartItemList>
        </>,
      );
      const lists = ["none left", "a tax"].map((title) => getComputedStyle(screen.getByTitle(title)).display);
      cleanup();
      return lists;
    };

    expect(display({ layout: "compact" })).toEqual(["none", "grid"]);
    expect(display({})).not.toContain("none");
  });

  it("does not show our own loading line over the site around", () => {
    render(
      <>
        <style>{parsed({}).css}</style>
        <div id="nprogress" title="loading line" />
      </>,
    );
    expect(getComputedStyle(screen.getByTitle("loading line")).display).toBe("none");
  });

  it("marks the field in use and fills an empty one as asked", () => {
    const lines = (variables: object) =>
      parsed({ variables })
        .css.split("\n")
        .filter((line) => /^:is\(.*::placeholder|:focus-visible/u.test(line));
    const fields = "[data-slot=input],[data-slot=input-group],[data-slot=select],[data-slot=textarea]";

    expect(
      lines({ focusOutline: "none", focusBoxShadow: "0 0 0 2px #111113", colorTextPlaceholder: "#62626a" }),
    ).toEqual([
      `:is(:is(${fields}),[data-slot=input-group-control])::placeholder{color:#62626a!important;opacity:1!important}`,
      `:is(${fields}):focus-within,:is(a,button,summary,[data-slot=checkbox]):focus-visible` +
        "{outline:none!important;box-shadow:0 0 0 2px #111113!important}",
    ]);
    expect(lines({})).toEqual([
      `:is(:is(${fields}),[data-slot=input-group-control])::placeholder` +
        "{color:rgb(0 0 0 / 0.6)!important;opacity:1!important}",
    ]);
  });

  it.each([
    [{}, "0 0 0", 0.6, 0.6],
    [{ theme: "night" }, "221 221 221", 0.6, 0.6],
    [{ variables: { colorText: "#30313d" } }, "48 49 61", 0.7, 0.7],
    [{ rules: { ".Page": { backgroundColor: "#ff90e8" } } }, "0 0 0", 0.65, 0.6],
  ])("keeps secondary text readable on the page and in a field: %j", (value, color, text, placeholder) => {
    const { css, theme } = parsed(value);

    expect(css).toContain(`--color-muted:rgb(${color} / ${text});`);
    expect(css).toContain(`::placeholder{color:rgb(${color} / ${placeholder})!important`);
    expect(getCheckoutThemeColors(theme).placeholder).toBe(`rgb(${color.replaceAll(" ", ",")}, ${placeholder})`);
  });

  it("styles a state of a part", () => {
    const { css } = parsed({
      rules: {
        ".Button:hover": { opacity: "0.9" },
        ".Input:focus": { boxShadow: "0 0 0 2px #111113" },
        ".Input--invalid:focus": { borderColor: "#d22b2b" },
        ".Input::placeholder": { color: "#62626a" },
      },
    });

    const input = ":is([data-slot=input],[data-slot=input-group],[data-slot=select],[data-slot=textarea])";
    expect(css.split("\n")).toEqual(
      expect.arrayContaining([
        "[data-slot=button]:is([data-color=primary],[data-color=accent]):hover{opacity:0.9!important}",
        `${input}:focus-within{box-shadow:0 0 0 2px #111113!important}`,
        `${input}:is([aria-invalid=true],:has([aria-invalid=true]),.danger *):focus-within{border-color:#d22b2b!important}`,
        `${input}::placeholder{color:#62626a!important}`,
      ]),
    );
    expect(warn).not.toHaveBeenCalled();
  });

  it("leaves out whatever is not a known name with a plain value, and says so once", () => {
    const { css, stripe, compact } = parsed({
      theme: "dark",
      layout: "tabs",
      labels: "inside",
      variables: {
        colorPrimary: "rebeccapurple",
        colorText: "rgb(0, 0, 0)",
        fontFamily: "x;} body{display:none",
        borderRadius: 8,
        "color-filled": "#ffffff",
        filled: "1 2 3",
        spacingUnit: null,
      },
      rules: {
        ".Button": { backgroundImage: "none", color: "url(https://example.com/a.png)", padding: "0 !important" },
        ".Tab": { display: "none", fill: "#ffffff" },
        ".TabLabel, .Page": { position: "fixed" },
        ".Label": "bold",
      },
    });

    expect(stripe).toEqual({
      variables: { borderRadius: "8" },
      rules: { ".Button": {}, ".Tab": { display: "none", fill: "#ffffff" }, ".TabLabel": {}, ".Label": {} },
    });
    expect(compact).toBe(false);
    expect(css).toContain("color-scheme:light;");
    expect(css).not.toMatch(/body\{|Tab|url\(|position|background-image|rebeccapurple/u);
    expect(warn.mock.calls).toEqual([
      [
        "Gumroad checkout: these parts of `appearance` are not supported: theme, layout, labels, " +
          "variables.colorPrimary, variables.colorText, variables.fontFamily, variables.color-filled, " +
          'variables.filled, variables.spacingUnit, rules[".Button"].backgroundImage, rules[".Button"].color, ' +
          'rules[".Button"].padding, rules[".TabLabel, .Page"].position, rules[".Label"]',
      ],
    ]);
  });

  it.each(["variables", "rules"])("names %s that are no object", (key) => {
    expect(parsed({ [key]: "red" })).toEqual(parsed({}));
    expect(warn.mock.calls).toEqual([[`Gumroad checkout: these parts of \`appearance\` are not supported: ${key}`]]);
  });

  it("hands Stripe only the parts that Stripe has", () => {
    const { css, stripe } = parsed({
      rules: {
        ".Alert, .Tab:hover": { color: "#111113" },
        ".SecondaryButton": { color: "#222222" },
        ".Page": { backgroundColor: "#ffffff" },
        ".Block, .Input": { color: "#333333" },
      },
    });

    expect(stripe.rules).toEqual({ ".Tab:hover": { color: "#111113" }, ".Block, .Input": { color: "#333333" } });
    expect(css).not.toContain("Tab");
  });

  it.each([null, undefined, "night", 1, [], [{ theme: "night" }]])("is ours for %j", (given) => {
    expect(parseAppearance(given)).toBeNull();
    expect(warn).not.toHaveBeenCalled();
  });
});

// Where a label stands in its field is a question for a browser: spec/requests/embedded_checkout_labels_spec.rb.
describe("labels inside the fields", () => {
  it.each([
    [
      "as we make them",
      {},
      ["calc(0.5rem + calc(1.25*0.75rem + 0px) + 1.375*1rem + 0.5rem + 2*1px)", "1rem", "1rem", "1rem", "0.75"],
    ],
    [
      "in pixels",
      {
        rules: {
          ".Input": { border: "0", fontSize: "17px", lineHeight: "24px", padding: "6px 16px" },
          ".Label--floating": { fontSize: "13px", lineHeight: "16px" },
          ".Label--resting": { fontSize: "17px", lineHeight: "20px" },
        },
      },
      ["calc(6px + calc(1*16px + 0px) + 1*24px + 6px + 2*0px)", "16px", "16px", "17px", "0.8"],
    ],
    [
      "with a side of its own",
      {
        rules: {
          ".Input": { border: "2px solid #111113", borderWidth: "3px", padding: "0 12px 4px", paddingLeft: "8px" },
          ".Input, .Block": { paddingLeft: "20px" },
          ".Label--floating": { padding: "0 0 2px" },
        },
      },
      ["calc(0px + calc(1.25*0.75rem + 2px) + 1.375*1rem + 4px + 2*3px)", "20px", "12px", "1rem", "0.75"],
    ],
    [
      "without a border",
      { rules: { ".Input": { border: "none" } } },
      ["calc(0.5rem + calc(1.25*0.75rem + 0px) + 1.375*1rem + 0.5rem + 2*0px)", "1rem", "1rem", "1rem", "0.75"],
    ],
    [
      "in pixels next to a base size of 20",
      { variables: { fontSizeBase: "20px" }, rules: { ".Label--floating": { lineHeight: "15px" } } },
      ["calc(0.5rem + calc(1*15px + 0px) + 1.375*1rem + 0.5rem + 2*1px)", "1rem", "1rem", "1rem", "0.6"],
    ],
  ])("give a field room for its label and one line: %s", (_, given, measures) => {
    render(<style>{parsed({ labels: "floating", ...given }).css}</style>);

    const page = getComputedStyle(document.documentElement);
    expect(
      ["--field-height", "--field-left", "--field-right", "--label-size", "--label-scale"].map((name) =>
        page.getPropertyValue(name),
      ),
    ).toEqual(measures);
    expect(warn).not.toHaveBeenCalled();
  });

  it("are the same in Stripe's fields and in ours, with what the look names over what we add", () => {
    const { stripe } = parsed({
      labels: "floating",
      rules: { ".Input": { padding: "6px 16px" }, ".Label--floating, .Page": { opacity: "1" }, ".Label": {} },
    });

    expect(stripe).toEqual({
      labels: "floating",
      variables: {},
      rules: {
        ".Input": { lineHeight: "1.375", padding: "6px 16px" },
        ".Label--floating": { fontSize: "0.75rem", lineHeight: "1.25", padding: "0", opacity: "1" },
        ".Label--resting": { lineHeight: "1.25" },
        ".Label": {},
      },
    });
  });

  it("take the color of a site at rest and in use", () => {
    const { css } = parsed({
      labels: "floating",
      rules: { ".Label--floating": { color: "#62626A" }, ".Label--resting": { color: "#A6A6AF" } },
    });

    expect(css).toMatch(
      /^\[data-slot=fieldset-title\]:not\(\[data-too-long\]\):has\([^{]+\):not\(:has\([^{]+\)\)\{.*color:#62626A!important/mu,
    );
    expect(css).toMatch(
      /^\[data-slot=fieldset-title\]:not\(\[data-too-long\]\):has\([^{]+value=""[^{]+\)\{.*color:#A6A6AF!important/mu,
    );
  });

  it.each([{}, { labels: "above" }])("are above for %j, whatever a rule says about a label inside", (given) => {
    const rules = { ".Label--floating": { opacity: "0.5" }, ".Label--resting": { opacity: "0.6" } };
    const { css, stripe } = parsed({ ...given, rules });

    expect(css).toBe(parsed({}).css);
    expect(css).not.toMatch(/--(?:field|label)-/u);
    expect(stripe).toEqual({ variables: {}, rules });
    expect(warn).not.toHaveBeenCalled();
  });
});

describe("our styles for Stripe's fields with the given look on top", () => {
  const ours = {
    variables: { colorText: "rgb(0 0 0)", spacingUnit: "0.25rem" },
    rules: { ".Input": { borderColor: "rgb(0 0 0)", padding: "1rem" }, ".Label": { color: "rgb(0 0 0)" } },
  };

  it("are ours when no look is given", () => {
    expect(mergeStripeAppearance(null, ours)).toBe(ours);
  });

  it("keep what the look does not name, and write what it names last", () => {
    const { theme, variables, rules } = mergeStripeAppearance(
      {
        theme: "night",
        variables: { colorText: "#f5f5f7" },
        rules: { ".Input": { border: "1px solid #2c2c31", padding: "13px" }, ".Tab": { border: "none" } },
      },
      ours,
    );

    expect(theme).toBe("night");
    expect(variables).toEqual({ colorText: "#f5f5f7", spacingUnit: "0.25rem" });
    expect(Object.entries(rules[".Input"] ?? {})).toEqual([
      ["borderColor", "rgb(0 0 0)"],
      ["border", "1px solid #2c2c31"],
      ["padding", "13px"],
    ]);
    expect(rules[".Label"]).toEqual({ color: "rgb(0 0 0)" });
    expect(rules[".Tab"]).toEqual({ border: "none" });
  });
});

describe("where the look comes from", () => {
  const siteAround = {};
  const say = (data: unknown, source: unknown = siteAround) =>
    act(() => window.dispatchEvent(Object.assign(new MessageEvent("message", { data }), { source })));
  const openWith = (fragment: string, { embedded = true, framed = true } = {}) => {
    window.location.hash = fragment;
    vi.stubGlobal("parent", framed ? siteAround : window);
    return renderHook(() => useFrameAppearance(embedded)).result;
  };
  const inAddress = (appearance: unknown) => `appearance=${encodeURIComponent(JSON.stringify(appearance))}`;
  const red = { variables: { colorPrimary: "#ff0000" } };
  const blue = { variables: { colorPrimary: "#0000ff" } };

  afterEach(() => {
    window.location.hash = "";
    vi.unstubAllGlobals();
  });

  it("is in the address for the first paint and in a message later", () => {
    const look = openWith(inAddress(red));
    expect(look.current?.theme.accent_color).toBe("#ff0000");

    say({ type: "appearance", appearance: blue });
    expect(look.current?.theme.accent_color).toBe("#0000ff");

    say({ type: "appearance", appearance: null });
    expect(look.current).toBeNull();
  });

  it("is ours until the page around gives one", () => {
    const look = openWith("");
    expect(look.current).toBeNull();

    say({ type: "appearance", appearance: red });
    expect(look.current?.theme.accent_color).toBe("#ff0000");
  });

  it("does not come from another window or another message", () => {
    const look = openWith("");

    say({ type: "appearance", appearance: red }, {});
    say({ type: "appearance", appearance: red }, window);
    say({ type: "height", appearance: red });
    say("appearance");
    expect(look.current).toBeNull();
  });

  it.each([
    ["a page of its own", { embedded: true, framed: false }],
    ["a frame that is no embedded checkout", { embedded: false, framed: true }],
  ])("never changes %s", (_, place) => {
    const look = openWith(inAddress(red), place);

    say({ type: "appearance", appearance: blue }, window.parent);
    expect(look.current).toBeNull();
  });

  it("is ours for an address that nobody can read, which the console says", () => {
    expect(openWith("appearance=%7Bred").current).toBeNull();
    expect(warn.mock.calls).toEqual([["Gumroad checkout: `appearance` in the address is not JSON"]]);
  });
});
