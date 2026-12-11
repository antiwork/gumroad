import { ChevronDown, Grid, ListUl } from "@boxicons/react";
import * as React from "react";

import { RichContentLayout } from "$app/parsers/richContent";

import { Popover, PopoverClose, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { Menu, MenuItemRadio } from "$app/components/ui/Menu";

const LAYOUTS = [
  { layout: "list", Icon: ListUl, name: "Files: List", label: "Show files as a list" },
  { layout: "grid", Icon: Grid, name: "Files: Grid", label: "Show files as a grid" },
] as const;

// Lives in the toolbar, not the page tab's menu: a product with one untitled page shows no tabs.
export const PageLayoutMenu = ({
  layout = "list",
  onChange,
}: {
  layout?: RichContentLayout | undefined;
  onChange: (layout: RichContentLayout) => void;
}) => {
  const current = LAYOUTS.find((option) => option.layout === layout) ?? LAYOUTS[0];
  return (
    <Popover>
      {/* No aria-label: the trigger names the files it changes, so its name is its visible text. */}
      <PopoverTrigger className="rounded px-2 py-1 all-unset hover:bg-active-bg">
        <current.Icon className="size-5" /> {current.name} <ChevronDown className="size-5" />
      </PopoverTrigger>
      <PopoverContent sideOffset={4} className="border-0 p-0 shadow-none">
        <Menu aria-label="File layout for buyers">
          {LAYOUTS.map(({ layout: option, Icon, label }) => (
            <PopoverClose key={option} asChild>
              <MenuItemRadio checked={option === current.layout} onClick={() => onChange(option)}>
                <Icon className="size-5" /> {label}
              </MenuItemRadio>
            </PopoverClose>
          ))}
        </Menu>
      </PopoverContent>
    </Popover>
  );
};
