import { capitalize } from "lodash-es";
import * as React from "react";

import { classNames } from "$app/utils/classNames";
import { selectAdjacentRadio } from "$app/utils/radioGroupKeyboard";

import { Button } from "$app/components/Button";
import {
  type CheckoutDesign,
  type CheckoutDesignOptions,
  ownTheme,
  resolveTheme,
} from "$app/components/CheckoutDashboard/checkoutDesign";
import { ThemeFields } from "$app/components/ThemeFields";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Switch } from "$app/components/ui/Switch";

// Wider apart than the real steps, which are too close to tell apart at icon size.
const SPACING_ICON_GAPS: Record<string, string> = {
  compact: "gap-0.5",
  standard: "gap-1",
  spacious: "gap-1.5",
};

export const CheckoutDesignSection = ({
  design,
  options,
  onChange,
  disabled,
}: {
  design: CheckoutDesign;
  options: CheckoutDesignOptions;
  onChange: (design: CheckoutDesign) => void;
  disabled: boolean;
}) => {
  const uid = React.useId();
  const switchRef = React.useRef<HTMLInputElement>(null);
  const update = (changes: Partial<CheckoutDesign>) => onChange({ ...design, ...changes });

  const { store_theme: storeTheme } = options;
  const theme = resolveTheme(design, storeTheme);
  const updateTheme = (changes: Partial<typeof theme>) => update(ownTheme({ ...theme, ...changes }, storeTheme));
  const matchesStore = Object.values(ownTheme(theme, storeTheme)).every((value) => value === null);
  const hasChosenSpacing = design.spacing in options.spacings;

  return (
    <section className="space-y-4 border-b border-border p-4 md:p-8">
      {/* Needed while the switch is off too: the preview then shows the store font. */}
      <link rel="preconnect" href="https://fonts.googleapis.com" crossOrigin="anonymous" />
      <link rel="preconnect" href="https://fonts.gstatic.com" crossOrigin="anonymous" />
      <link rel="stylesheet" href={options.fonts_css_source} />
      <header className="flex items-center justify-between gap-4">
        <h2>Design</h2>
        {design.enabled && !matchesStore ? (
          <button
            type="button"
            className="cursor-pointer border-none bg-transparent p-0 text-right font-[inherit] text-base underline disabled:cursor-not-allowed disabled:opacity-30"
            disabled={disabled}
            onClick={() => {
              updateTheme(storeTheme);
              // This button goes away once the values match, which would drop keyboard focus.
              switchRef.current?.focus();
            }}
          >
            Use store font, colors and corners
          </button>
        ) : null}
      </header>
      <div className="space-y-2">
        <Switch
          ref={switchRef}
          checked={design.enabled}
          onChange={(e) => update({ enabled: e.target.checked })}
          disabled={disabled}
          label="Give checkout its own design"
          aria-describedby={`${uid}-description`}
        />
        <p id={`${uid}-description`} className="text-muted">
          {design.enabled ? (
            "Font, colors and corners follow your store until you change them here. A cart with other sellers' products keeps Gumroad's look."
          ) : (
            <>
              Checkout follows your store design.{" "}
              <a href={Routes.settings_profile_path()}>Change your store's look in profile settings</a>.
            </>
          )}
        </p>
      </div>
      {design.enabled ? (
        <div className="grid gap-8 pt-4">
          <ThemeFields
            value={theme}
            onChange={updateTheme}
            fonts={options.fonts}
            borderRadii={options.border_radii}
            disabled={disabled}
            twoColumnsAtLg
          />
          <Fieldset>
            <FieldsetTitle>Spacing</FieldsetTitle>
            <div
              className="grid grid-cols-1 gap-4 sm:grid-cols-3"
              role="radiogroup"
              aria-label="Spacing"
              onKeyDown={selectAdjacentRadio}
            >
              {Object.keys(options.spacings).map((spacing, index) => {
                const isSelected = spacing === design.spacing;
                const isTabStop = hasChosenSpacing ? isSelected : index === 0;
                return (
                  <Button
                    role="radio"
                    key={spacing}
                    aria-checked={isSelected}
                    tabIndex={isTabStop ? 0 : -1}
                    onClick={() => update({ spacing })}
                    disabled={disabled}
                    className={classNames("justify-start!", isSelected && "border-accent! ring-1 ring-accent")}
                  >
                    <span
                      aria-hidden
                      className={classNames(
                        "flex size-5 shrink-0 flex-col justify-center",
                        SPACING_ICON_GAPS[spacing] ?? "gap-1",
                      )}
                    >
                      <span className="h-0.5 bg-current" />
                      <span className="h-0.5 bg-current" />
                      <span className="h-0.5 bg-current" />
                    </span>
                    {capitalize(spacing)}
                  </Button>
                );
              })}
            </div>
          </Fieldset>
        </div>
      ) : null}
    </section>
  );
};
