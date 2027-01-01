import { FontFamily } from "@boxicons/react";
import { capitalize } from "lodash-es";
import * as React from "react";

import { classNames } from "$app/utils/classNames";
import { selectAdjacentRadio } from "$app/utils/radioGroupKeyboard";
import { DEFAULT_THEME_FONT } from "$app/utils/themePreview";

import { Button } from "$app/components/Button";
import { ColorPicker } from "$app/components/ui/ColorPicker";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Label } from "$app/components/ui/Label";

// Mirrors SellerProfile::FONT_CHOICES in app/models/seller_profile.rb, for pages whose server props
// do not carry the list. The model validates inclusion, so adding a font here without adding it
// there fails the save.
const FONT_CHOICES = [DEFAULT_THEME_FONT, "Inter", "Domine", "Merriweather", "Roboto Slab", "Roboto Mono"];
const FONT_DESCRIPTIONS: Record<string, string> = {
  "ABC Favorit": "Quirky and unique sans-serif",
  Inter: "Simple and modern sans-serif",
  Domine: "Modern and bold serif",
  Merriweather: "Sturdy and pleasant serif",
  "Roboto Slab": "Personable and fun serif",
  "Roboto Mono": "Technical and monospace",
};

// Shortcuts for the two color pickers. A preset is selected while both pickers match it.
// "Default" mirrors the SellerProfile after_initialize defaults.
const COLOR_PRESETS = [
  { name: "Default", background_color: "#ffffff", highlight_color: "#ff90e8" },
  { name: "Black and white", background_color: "#ffffff", highlight_color: "#000000" },
  { name: "Dark", background_color: "#000000", highlight_color: "#ffffff" },
];

// Keys are the values SellerProfile stores. "none" reads as "no corners" under a Corners title.
const BORDER_RADIUS_LABELS: Record<string, string> = { none: "Square" };

type Theme = { font: string; background_color: string; highlight_color: string; border_radius: string };

export const ThemeFields = ({
  value,
  onChange,
  fonts = FONT_CHOICES,
  borderRadii,
  disabled,
  twoColumnsAtLg = false,
}: {
  value: Theme;
  onChange: (update: Partial<Theme>) => void;
  fonts?: string[];
  // The saved value and the CSS length it stands for.
  borderRadii: Record<string, string>;
  disabled: boolean;
  // Beside the navigation and a preview, a small desktop window is too narrow for 3 fonts or 4 corners in a row.
  twoColumnsAtLg?: boolean;
}) => {
  const uid = React.useId();
  // Stored six-digit colors keep the case they were saved with; only shorthand is lowercased.
  const selectedColorPreset = COLOR_PRESETS.find(
    (preset) =>
      preset.background_color === value.background_color.toLowerCase() &&
      preset.highlight_color === value.highlight_color.toLowerCase(),
  );
  // A stored font that is no longer one of the choices matches none; the first choice then takes
  // the group's tab stop.
  const hasChosenFont = fonts.includes(value.font);
  const hasChosenRadius = value.border_radius in borderRadii;

  return (
    <>
      <Fieldset>
        <FieldsetTitle>Font</FieldsetTitle>
        <div
          className={classNames(
            "grid grid-cols-1 gap-4 sm:grid-cols-2 md:grid-cols-3",
            twoColumnsAtLg && "lg:max-xl:grid-cols-2",
          )}
          role="radiogroup"
          aria-label="Font"
          onKeyDown={selectAdjacentRadio}
        >
          {fonts.map((font, index) => {
            const isSelected = font === value.font;
            const isTabStop = hasChosenFont ? isSelected : index === 0;
            return (
              <Button
                role="radio"
                key={font}
                aria-checked={isSelected}
                tabIndex={isTabStop ? 0 : -1}
                onClick={() => onChange({ font })}
                style={{ fontFamily: font === DEFAULT_THEME_FONT ? undefined : font }}
                disabled={disabled}
                className={classNames(
                  "items-start! justify-start! gap-3! text-left",
                  // Accent outline only for the selected state — no lift or drop shadow
                  // (Sahil, #6233). These cards sit in the dashboard, not the preview, so
                  // --accent here is the fixed dashboard pink and cannot match the border.
                  isSelected && "border-accent! ring-1 ring-accent",
                )}
              >
                <FontFamily className="size-5 shrink-0" />
                <div>
                  <h4 className="font-bold">{font}</h4>
                  {FONT_DESCRIPTIONS[font]}
                </div>
              </Button>
            );
          })}
        </div>
      </Fieldset>
      <Fieldset>
        <FieldsetTitle>Colors</FieldsetTitle>
        <div
          className="grid grid-cols-1 gap-4 sm:grid-cols-3"
          role="radiogroup"
          aria-label="Color presets"
          onKeyDown={selectAdjacentRadio}
        >
          {COLOR_PRESETS.map((preset, index) => {
            const isSelected = preset === selectedColorPreset;
            // Custom colors match no preset; the first one then takes the group's tab stop.
            const isTabStop = selectedColorPreset ? isSelected : index === 0;
            return (
              <Button
                role="radio"
                key={preset.name}
                aria-checked={isSelected}
                tabIndex={isTabStop ? 0 : -1}
                onClick={() =>
                  onChange({
                    background_color: preset.background_color,
                    highlight_color: preset.highlight_color,
                  })
                }
                disabled={disabled}
                className={classNames("justify-start!", isSelected && "border-accent! ring-1 ring-accent")}
              >
                <span
                  aria-hidden
                  className="size-5 shrink-0 rounded-full border border-border"
                  style={{
                    background: `linear-gradient(135deg, ${preset.background_color} 50%, ${preset.highlight_color} 50%)`,
                  }}
                />
                {preset.name}
              </Button>
            );
          })}
        </div>
        <div className="mt-4 grid w-fit grid-cols-[max-content_max-content] gap-y-4">
          <Label className="col-span-2 grid! grid-cols-subgrid items-center" htmlFor={`${uid}-backgroundColor`}>
            Background color
            <ColorPicker
              id={`${uid}-backgroundColor`}
              value={value.background_color}
              onChange={(evt) => onChange({ background_color: evt.target.value })}
              disabled={disabled}
            />
          </Label>
          <Label className="col-span-2 grid! grid-cols-subgrid items-center" htmlFor={`${uid}-highlightColor`}>
            Highlight color
            <ColorPicker
              id={`${uid}-highlightColor`}
              value={value.highlight_color}
              onChange={(evt) => onChange({ highlight_color: evt.target.value })}
              disabled={disabled}
            />
          </Label>
        </div>
      </Fieldset>
      <Fieldset>
        <FieldsetTitle>Corners</FieldsetTitle>
        <div
          className={classNames("grid grid-cols-1 gap-4 sm:grid-cols-4", twoColumnsAtLg && "lg:max-xl:grid-cols-2")}
          role="radiogroup"
          aria-label="Corners"
          onKeyDown={selectAdjacentRadio}
        >
          {Object.entries(borderRadii).map(([name, radius], index) => {
            const isSelected = name === value.border_radius;
            const isTabStop = hasChosenRadius ? isSelected : index === 0;
            return (
              <Button
                role="radio"
                key={name}
                aria-checked={isSelected}
                tabIndex={isTabStop ? 0 : -1}
                onClick={() => onChange({ border_radius: name })}
                disabled={disabled}
                className={classNames("justify-start!", isSelected && "border-accent! ring-1 ring-accent")}
              >
                <span
                  aria-hidden
                  className="size-5 shrink-0 border-t-2 border-l-2 border-current"
                  style={{ borderTopLeftRadius: radius }}
                />
                {BORDER_RADIUS_LABELS[name] ?? capitalize(name)}
              </Button>
            );
          })}
        </div>
      </Fieldset>
    </>
  );
};
