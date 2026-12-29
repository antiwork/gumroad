import { ChevronDown, TurnRight, X } from "@boxicons/react";
import * as React from "react";
import ReactSelect, {
  ClearIndicatorProps,
  components,
  ControlProps,
  DropdownIndicatorProps,
  GroupBase,
  InputProps,
  MenuListProps,
  MultiValueProps,
  OptionProps,
  Props as ReactSelectProps,
  SelectInstance,
} from "react-select";

import { escapeRegExp } from "$app/utils";
import { classNames } from "$app/utils/classNames";

import { stateBorderStyles, useFieldset } from "$app/components/ui/Fieldset";
import { Pill } from "$app/components/ui/Pill";

export type Option = { id: string; label: string; isSubOption?: boolean; disabled?: boolean };

export type CustomOption = (option: Option) => React.ReactNode;
type CustomProps = {
  customOption: null | CustomOption;
  menuListId: null | string;
  focusedOptionId: null | string;
  setFocusedOptionId?: (id: null | string) => void;
  maxLength: number | null;
  inputElRef: React.MutableRefObject<HTMLInputElement | null>;
  suppressMenuOpenRef: React.MutableRefObject<boolean>;
  pinClearIndicator: boolean;
};
const CustomPropsContext = React.createContext<CustomProps>({
  customOption: null,
  menuListId: null,
  focusedOptionId: null,
  maxLength: null,
  inputElRef: { current: null },
  suppressMenuOpenRef: { current: false },
  pinClearIndicator: false,
});

export type Props<IsMulti extends boolean = boolean> = Omit<
  ReactSelectProps<Option, IsMulti>,
  | "components"
  | "getOptionLabel"
  | "getOptionValue"
  | "openMenuOnFocus"
  | "menuIsOpen"
  | "onMenuOpen"
  | "onMenuClose"
  | "filterOption"
  | "styles"
> & {
  customOption?: CustomOption;
  allowMenuOpen?: () => boolean;
  maxLength?: number;
  // Keeps the clear-all control in the control's top-right corner, apart from wrapped value pills,
  // so it can't be mistaken for (or tapped instead of) the last pill's own remove control.
  pinClearIndicator?: boolean;
};

// Forward a ref to react-select so parents can call .focus(), .blur(), etc.
const SelectInner = <IsMulti extends boolean>(
  { pinClearIndicator = false, ...props }: Props<IsMulti>,
  ref: React.ForwardedRef<SelectInstance<Option, IsMulti, GroupBase<Option>>>,
) => {
  const [isMenuOpen, setIsMenuOpen] = React.useState(false);
  const [focusedOptionId, setFocusedOptionId] = React.useState<null | string>(null);

  const handleMenuOpen = () => {
    setIsMenuOpen(true);
  };

  const handleMenuClose = () => {
    setIsMenuOpen(false);
    setFocusedOptionId(null);
  };

  const menuListId = React.useId();
  const inputElRef = React.useRef<HTMLInputElement | null>(null);
  const suppressMenuOpenRef = React.useRef(false);
  const customProps = React.useMemo(
    () => ({
      customOption: props.customOption ?? null,
      menuListId,
      focusedOptionId,
      setFocusedOptionId,
      maxLength: props.maxLength ?? null,
      inputElRef,
      suppressMenuOpenRef,
      pinClearIndicator,
    }),
    [props.customOption, focusedOptionId, pinClearIndicator],
  );

  return (
    <CustomPropsContext.Provider value={customProps}>
      <ReactSelect
        {...props}
        ref={ref}
        isOptionDisabled={(option) => option.disabled ?? false}
        instanceId={props.inputId ?? menuListId}
        className={classNames("relative", "[&_[aria-expanded=true]]:rounded-b-none", props.className)}
        components={{
          ClearIndicator,
          Control,
          DropdownIndicator,
          IndicatorSeparator,
          Input,
          LoadingIndicator,
          MenuList,
          MultiValue,
          Option,
        }}
        getOptionLabel={(option) => option.label}
        getOptionValue={(option) => option.id}
        // The menu would cover the reason under an invalid select. A click still opens it.
        openMenuOnFocus={!props["aria-invalid"]}
        menuIsOpen={isMenuOpen}
        onMenuClose={handleMenuClose}
        onMenuOpen={() => {
          // A keyboard clear puts focus back on the input, and openMenuOnFocus would open the menu on
          // the way there. The clear consumes that one open so it does not.
          if (suppressMenuOpenRef.current) {
            suppressMenuOpenRef.current = false;
            return;
          }
          if (props.allowMenuOpen?.() ?? true) handleMenuOpen();
        }}
        filterOption={filterOptionFn}
        formatOptionLabel={formatOptionLabel}
        styles={{
          clearIndicator: () => ({}),
          control: () => ({}),
          dropdownIndicator: () => ({}),
          indicatorsContainer: () => ({ display: "contents" }),
          input: (baseCSS) => ({ ...baseCSS, margin: 0, padding: 0, color: undefined }),
          menu: () => ({}),
          placeholder: (baseCSS) => ({ ...baseCSS, margin: 0 }),
          singleValue: (baseCSS) => ({ ...baseCSS, margin: 0, color: undefined }),
          valueContainer: (baseCSS, props) => ({
            ...baseCSS,
            padding: 0,
            ...(props.selectProps.menuIsOpen ? { borderBottomLeftRadius: 0, borderBottomRightRadius: 0 } : {}),
            ...(Array.isArray(props.selectProps.value) && props.selectProps.value.length > 0
              ? { margin: "var(--spacer-1) calc(var(--spacer-2) * -1)", gap: "var(--spacer-1) var(--spacer-2)" }
              : { margin: 0 }),
          }),
        }}
      />
    </CustomPropsContext.Provider>
  );
};

/* eslint-disable-next-line @typescript-eslint/consistent-type-assertions */
export const Select = React.forwardRef(SelectInner) as unknown as <IsMulti extends boolean>(
  props: Props<IsMulti> & {
    ref?: React.Ref<SelectInstance<Option, IsMulti, GroupBase<Option>>>;
  },
) => React.ReactElement;

// Regex groupings are important to be kept in sync with `formatOptionLabel` method
const filterRegex = (query: string) => new RegExp(`(.*?)(${escapeRegExp(query)})(.*)`, "iu");

const filterOptionFn: ReactSelectProps<Option>["filterOption"] = ({ data: { disabled }, label }, query) => {
  if (query.length === 0) return true;
  if (disabled) return false;
  return filterRegex(query).test(label);
};

const formatOptionLabel: NonNullable<ReactSelectProps<Option>["formatOptionLabel"]> = (
  { label, isSubOption },
  { inputValue },
) => {
  const result = inputValue.length > 0 ? filterRegex(inputValue).exec(label) : null;

  if (result) {
    const [_, before, matchingInput, after] = result;
    return (
      <span>
        {before}
        <em>{matchingInput}</em>
        {after}
      </span>
    );
  }
  return (
    <span>
      {isSubOption ? <TurnRight className="mr-2 size-5" /> : null}
      {label}
    </span>
  );
};

const LoadingIndicator = () => null;
const IndicatorSeparator = () => null;

// Let action buttons activate natively instead of selecting an option or opening the menu.
const stopButtonActivationPropagation = (event: React.KeyboardEvent<HTMLButtonElement>) => {
  if (event.key === "Enter" || event.key === " ") event.stopPropagation();
};

const ClearIndicator = <IsMulti extends boolean>(props: ClearIndicatorProps<Option, IsMulti>) => {
  const { inputElRef, suppressMenuOpenRef, pinClearIndicator } = React.useContext(CustomPropsContext);

  return (
    <components.ClearIndicator
      {...props}
      // The top margin centers it on a single-row control (min-h-12), which is also the first pill row.
      className={pinClearIndicator ? "mt-3.5 ml-4 flex self-start" : undefined}
      innerProps={{ ...props.innerProps, "aria-hidden": undefined }}
    >
      <button
        type="button"
        className="cursor-pointer all-unset"
        aria-label="Clear value"
        onClick={(event) => {
          // react-select already handles mouse/touch clearing on the wrapper.
          if (event.detail !== 0) return;
          props.clearValue();
          // The button unmounts with the value it cleared, so a keyboard clear would otherwise leave
          // focus on the body. Put it back on the control's input, where react-select's own mouse
          // path leaves it, without opening the menu on the way.
          if (inputElRef.current && document.activeElement !== inputElRef.current) {
            suppressMenuOpenRef.current = props.selectProps.openMenuOnFocus;
            inputElRef.current.focus();
          }
        }}
        onKeyDown={stopButtonActivationPropagation}
      >
        <X className="size-5" />
      </button>
    </components.ClearIndicator>
  );
};

const DropdownIndicator = <IsMulti extends boolean>(props: DropdownIndicatorProps<Option, IsMulti>) =>
  props.isMulti ? null : (
    <components.DropdownIndicator {...props}>
      <ChevronDown
        aria-hidden="true"
        className={classNames(
          "size-5 text-muted transition-transform duration-200 ease-out motion-reduce:transition-none",
          props.selectProps.menuIsOpen && "rotate-180",
        )}
      />
    </components.DropdownIndicator>
  );

const Control = <IsMulti extends boolean>(props: ControlProps<Option, IsMulti>) => {
  const { state } = useFieldset();

  return (
    <components.Control
      className={classNames(
        "relative inline-flex min-h-12 w-full items-center gap-2 rounded border border-border px-4 py-0",
        stateBorderStyles[state],
        state === "default" && "mobile-app:border-transparent",
        props.menuIsOpen && "rounded-b-none",
        "bg-background text-foreground mobile-app:bg-active-bg",
        "focus-within:outline-2 focus-within:outline-offset-0 focus-within:outline-accent",
        "[&>.icon]:text-muted",
        props.isDisabled && "cursor-not-allowed opacity-30 [&_input]:opacity-100",
      )}
      {...props}
    >
      {props.children}
    </components.Control>
  );
};

const MENU_VIEWPORT_MARGIN = 8;
// Never clamp below this; a shorter menu is harder to use than one that overflows the viewport.
const MIN_MENU_HEIGHT = 140;

const MenuList = <IsMulti extends boolean>(props: MenuListProps<Option, IsMulti>) => {
  const menuListId = React.useContext(CustomPropsContext).menuListId;
  const listRef = React.useRef<HTMLDivElement | null>(null);
  const [maxHeight, setMaxHeight] = React.useState(props.maxHeight);

  // The menu is absolutely positioned below the control with a fixed max height, so on short
  // viewports it can run past the bottom of the window. Clamp it to the space available below
  // the control (a long list then scrolls internally instead of clipping off-screen).
  //
  // The select can also sit inside a scroll container that clips at its own edge well before
  // the viewport does — most notably a modal dialog, whose content box is overflow-y-auto
  // (see Modal.tsx). In that case clamping only against the window leaves the menu taller
  // than the space inside the dialog, so results past the dialog's bottom edge are cut off
  // and unreachable. Clamp against every clipping ancestor's bottom edge as well, so the menu
  // grows its own internal scrollbar instead. We check all ancestors (not just the nearest
  // clipping one) because an element's bounding box doesn't account for clipping by ancestors
  // further up — an inner scroll container can report a bottom edge that extends past an outer
  // clipping wrapper, and the tightest visible boundary is what matters.
  React.useLayoutEffect(() => {
    const control = listRef.current?.offsetParent;
    if (!(control instanceof HTMLElement)) return;
    let bottomLimit = window.innerHeight;
    for (let ancestor = control.parentElement; ancestor; ancestor = ancestor.parentElement) {
      const { overflowY } = getComputedStyle(ancestor);
      if (overflowY === "auto" || overflowY === "scroll" || overflowY === "hidden" || overflowY === "clip") {
        bottomLimit = Math.min(bottomLimit, ancestor.getBoundingClientRect().bottom);
      }
    }
    const spaceBelow = bottomLimit - control.getBoundingClientRect().bottom - MENU_VIEWPORT_MARGIN;
    setMaxHeight(Math.min(props.maxHeight, Math.max(spaceBelow, MIN_MENU_HEIGHT)));
    // `props.children` is a dependency because the control can grow while the menu is open
    // (multi-selects add value pills), moving the menu's top edge.
  }, [props.maxHeight, props.children]);

  const setRefs = React.useCallback(
    (node: HTMLDivElement | null) => {
      listRef.current = node;
      // react-select supplies a callback for its MenuList override.
      if (typeof props.innerRef === "function") props.innerRef(node);
    },
    [props.innerRef],
  );

  return (
    <div
      role="listbox"
      aria-multiselectable={props.isMulti || undefined}
      ref={setRefs}
      style={{ maxHeight }}
      id={menuListId ?? undefined}
      className={classNames(
        "absolute top-full left-0 z-10 block w-full overflow-auto rounded-b border border-border bg-background py-2 text-foreground shadow [--color:var(--contrast-filled)]",
      )}
    >
      {props.children}
    </div>
  );
};

const MultiValue = <IsMulti extends boolean>(props: MultiValueProps<Option, IsMulti>) => (
  <div {...props.removeProps} className="max-w-full min-w-0">
    <Pill
      asChild
      color="primary"
      className="max-w-full cursor-pointer text-left font-[inherit] text-[length:inherit] max-sm:rounded-3xl"
    >
      <button type="button" disabled={props.isDisabled} onKeyDown={stopButtonActivationPropagation}>
        <span className="min-w-0 break-words whitespace-normal">{props.data.label}</span>
        <X className="ml-2 size-5 shrink-0" />
      </button>
    </Pill>
  </div>
);

const Input = <IsMulti extends boolean>(props: InputProps<Option, IsMulti>) => {
  const customProps = React.useContext(CustomPropsContext);

  // override the inner aria-owns and aria-controls as they point to the incorrect id
  return (
    <components.Input
      {...props}
      innerRef={(el) => {
        customProps.inputElRef.current = el;
        props.innerRef?.(el);
      }}
      className="-mx-4 max-w-none flex-1 border-none bg-transparent shadow-none outline-none"
      aria-owns={customProps.menuListId ?? undefined}
      aria-controls={customProps.menuListId ?? undefined}
      aria-haspopup="listbox"
      aria-activedescendant={customProps.focusedOptionId ?? undefined}
      maxLength={customProps.maxLength ?? undefined}
    />
  );
};

const Option = <IsMulti extends boolean>(props: OptionProps<Option, IsMulti>) => {
  const innerProps = props.innerProps;
  const customProps = React.useContext(CustomPropsContext);

  React.useEffect(() => {
    if (props.isFocused) customProps.setFocusedOptionId?.(innerProps.id ?? null);
  }, [props.isFocused]);

  return (
    <div
      className={classNames(
        "flex items-center",
        "px-4 py-2",
        "cursor-pointer",
        props.isFocused && "bg-primary text-primary-foreground",
      )}
      ref={props.innerRef}
      id={innerProps.id}
      key={innerProps.key}
      onClick={innerProps.onClick}
      onMouseMove={innerProps.onMouseMove}
      onMouseOver={innerProps.onMouseOver}
      tabIndex={innerProps.tabIndex}
      role="option"
      aria-selected={innerProps["aria-selected"]}
      aria-disabled={props.isDisabled}
    >
      {customProps.customOption?.({ id: props.label, label: props.label }) ?? props.children}
    </div>
  );
};
