import * as React from "react";

import { NavigationButton } from "$app/components/Button";
import { type CompletedPurchase } from "$app/components/Checkout/completedPurchaseStore";
import { Thumbnail } from "$app/components/Product/Thumbnail";
import { Avatar } from "$app/components/ui/Avatar";
import { Card, CardContent } from "$app/components/ui/Card";

export const CompletedPurchaseNotice = ({ purchase: { free, items, store } }: { purchase: CompletedPurchase }) => {
  const showThumbnails = items.some(({ thumbnailUrl }) => thumbnailUrl);
  const onlyOneToOpen = items.filter(({ contentUrl }) => contentUrl).length === 1;

  return (
    <Card className="mx-auto w-full max-w-2xl">
      <CardContent asChild>
        <h2>
          {free ? `You signed up${store ? ` with ${store.name}` : ""} for free` : "Your purchase was successful!"}
        </h2>
      </CardContent>
      <ul role="list" className="list-none divide-y divide-solid divide-border pl-0">
        {items.map(({ id, name, thumbnailUrl, contentUrl }, index) => {
          // The same version bought twice shares a name, so their links need the position to differ.
          const sharesName = items.some((other) => other.id !== id && other.name === name);
          return (
            <CardContent key={id} asChild>
              <li>
                <div className="flex min-w-0 flex-1 items-center gap-4">
                  {showThumbnails ? (
                    <div className="size-12 shrink-0 overflow-hidden rounded border border-border bg-active-bg">
                      {/* The native type only picks a stand-in drawing, which a missing thumbnail does not show here. */}
                      {thumbnailUrl ? (
                        <Thumbnail url={thumbnailUrl} nativeType="digital" className="size-full object-cover" />
                      ) : null}
                    </div>
                  ) : null}
                  <div dir="auto" className="min-w-0 flex-1 font-bold wrap-anywhere">
                    {name}
                  </div>
                </div>
                {contentUrl ? (
                  <NavigationButton
                    href={contentUrl}
                    color={onlyOneToOpen ? "accent" : undefined}
                    size={items.length === 1 ? undefined : "sm"}
                    className={items.length === 1 ? "basis-full" : "shrink-0"}
                    aria-label={`View content: ${name}${sharesName ? ` (item ${index + 1})` : ""}`}
                  >
                    View content
                  </NavigationButton>
                ) : null}
              </li>
            </CardContent>
          );
        })}
      </ul>
      {store ? (
        <CardContent>
          <div className="flex min-w-0 flex-1 items-center gap-2">
            {store.avatarUrl ? <Avatar src={store.avatarUrl} alt="" /> : null}
            <span dir="auto" className="min-w-0 wrap-anywhere">
              {store.name}
            </span>
          </div>
          <NavigationButton href={store.url} size="sm" className="shrink-0">
            Visit store
          </NavigationButton>
        </CardContent>
      ) : null}
    </Card>
  );
};
