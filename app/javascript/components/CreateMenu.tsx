import { Plus } from "@boxicons/react";
import { Link } from "@inertiajs/react";
import * as React from "react";

import { classNames } from "$app/utils/classNames";
import { type OmnibarShortcut } from "$app/utils/omnibar";

import { Button } from "$app/components/Button";
import { useAppDomain } from "$app/components/DomainSettings";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { Popover, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { focusFirstMenuItem, Menu, MenuItem, moveMenuFocus } from "$app/components/ui/Menu";

/** What this user may create from any page: the + menu's rows and the search bar's quick actions. */
export const useCreateActions = (): OmnibarShortcut[] => {
  const routeParams = { host: useAppDomain() };
  const policies = useLoggedInUser()?.policies;
  return [
    {
      id: "new-product",
      title: "New product",
      href: Routes.new_product_url(routeParams),
      allowed: policies?.product.create,
    },
    {
      id: "new-email",
      title: "New email",
      href: Routes.new_email_url(routeParams),
      allowed: policies?.installment.create,
    },
    {
      id: "new-workflow",
      title: "New workflow",
      href: Routes.new_workflow_url(routeParams),
      allowed: policies?.workflow.create,
    },
  ].flatMap(({ allowed, ...action }) => (allowed ? [{ ...action, keywords: "create add" }] : []));
};

// The seller's subdomain renders this menu too, and Inertia cannot visit the app domain from there.
const isSameOrigin = (href: string) => new URL(href, window.location.href).origin === window.location.origin;

export const CreateMenu = ({ onDark = false, className }: { onDark?: boolean; className?: string }) => {
  const actions = useCreateActions();
  const [open, setOpen] = React.useState(false);
  if (actions.length === 0) return null;

  return (
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverTrigger
        asChild
        className={classNames(
          "focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-solid",
          onDark ? "focus-visible:outline-white" : "focus-visible:outline-foreground",
        )}
      >
        <Button
          color="accent"
          size="icon"
          aria-label="Create"
          title="Create"
          className={classNames("size-10 shrink-0", className)}
        >
          <Plus className="size-5" aria-hidden />
        </Button>
      </PopoverTrigger>
      <PopoverContent
        side="bottom"
        align="end"
        sideOffset={4}
        collisionPadding={8}
        showArrow={false}
        usePortal
        aria-label="Create"
        className="max-h-(--radix-popover-content-available-height) min-w-48 overflow-y-auto p-0 shadow-none"
        onOpenAutoFocus={focusFirstMenuItem}
        onKeyDown={moveMenuFocus}
        onClick={() => setOpen(false)}
      >
        <Menu
          aria-label="Create"
          className="flex flex-col border-0 p-1 dashboard-weights shadow-none [&>[role=menuitem]]:min-h-10 [&>[role=menuitem]]:rounded-sm [&>[role=menuitem]]:px-3"
        >
          {actions.map(({ id, title, href }) => {
            const Component = isSameOrigin(href) ? Link : "a";
            return (
              <MenuItem key={id} asChild>
                <Component href={href} className="no-underline">
                  {title}
                </Component>
              </MenuItem>
            );
          })}
        </Menu>
      </PopoverContent>
    </Popover>
  );
};
