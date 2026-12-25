import { Pencil, Star, TwitterX, Youtube } from "@boxicons/react";
import * as React from "react";

import { CreatorProfile } from "$app/parsers/profile";
import { hasCartItems } from "$app/utils/cart";

import { NavigationButton } from "$app/components/Button";
import { CartNavigationButton } from "$app/components/Checkout/CartNavigationButton";
import { useCartItemsCount } from "$app/components/Checkout/useCartItemsCount";
import { useAppDomain } from "$app/components/DomainSettings";
import { PoweredByFooter } from "$app/components/PoweredByFooter";
import { TopCreatorBadge } from "$app/components/Product/AuthorByline";
import { FollowForm } from "$app/components/Profile/FollowForm";
import { Avatar } from "$app/components/ui/Avatar";
import { useIsAboveBreakpoint } from "$app/components/useIsAboveBreakpoint";
import { WithTooltip } from "$app/components/WithTooltip";

type LayoutProps = {
  creatorProfile: CreatorProfile;
  hideFollowForm?: boolean;
  // Off by default: this layout also runs the product editor's preview and the profile settings
  // preview, where a buyer currency control belongs to nobody and a reload discards unsaved edits.
  currencySelector?: boolean | undefined;
  shownCurrency?: string | null | undefined;
  children?: React.ReactNode;
};

export const Layout = ({ creatorProfile, hideFollowForm, currencySelector, shownCurrency, children }: LayoutProps) => {
  const cartItemsCount = useCartItemsCount();
  const appDomain = useAppDomain();
  const isDesktop = useIsAboveBreakpoint("lg");
  const hideSubscribeForm = hideFollowForm || Boolean(creatorProfile.hide_follow_form);
  const youtubeChannelId = creatorProfile.youtube_channel_id;

  const headerButtons =
    creatorProfile.can_edit || creatorProfile.twitter_handle || youtubeChannelId || hasCartItems(cartItemsCount) ? (
      <div className="flex max-w-full shrink-0 flex-wrap items-center gap-2 lg:ml-auto lg:flex-nowrap lg:gap-3">
        {creatorProfile.can_edit ? (
          <NavigationButton color="filled" className="whitespace-nowrap" href={Routes.profile_url({ host: appDomain })}>
            <Pencil className="size-5" />
            Edit profile
          </NavigationButton>
        ) : null}
        {creatorProfile.twitter_handle ? (
          <NavigationButton
            outline
            href={`https://twitter.com/${creatorProfile.twitter_handle}`}
            target="_blank"
            aria-label={`@${creatorProfile.twitter_handle} on X`}
          >
            <TwitterX pack="brands" className="size-5" />
          </NavigationButton>
        ) : null}
        {youtubeChannelId ? (
          <NavigationButton
            outline
            href={`https://www.youtube.com/channel/${encodeURIComponent(youtubeChannelId)}`}
            target="_blank"
            aria-label="YouTube"
          >
            <Youtube pack="brands" className="size-5" />
          </NavigationButton>
        ) : null}
        <CartNavigationButton />
      </div>
    ) : null;

  return (
    <div className="flex min-h-screen flex-col">
      <header className="z-20 border-b border-border bg-background text-lg lg:px-4 lg:py-6">
        <div className="mx-auto flex max-w-6xl flex-col lg:flex-row lg:items-center lg:gap-6">
          <div className="flex flex-wrap items-center gap-4 p-4 lg:contents">
            <div className="flex min-w-0 grow basis-60 items-center gap-3 lg:basis-80 lg:gap-4">
              {creatorProfile.avatar_url ? (
                <Avatar className="w-12 object-cover lg:w-14" src={creatorProfile.avatar_url} alt="Profile Picture" />
              ) : null}
              <div className="grid min-w-0 gap-1">
                <a
                  href={Routes.root_path()}
                  className="flex min-w-0 items-center gap-2 leading-snug no-underline lg:text-xl"
                >
                  <span className="line-clamp-2 min-w-0 break-words">{creatorProfile.name}</span>
                  {creatorProfile.is_verified ? (
                    <WithTooltip tip="Top creator" position="bottom" className="shrink-0">
                      <TopCreatorBadge />
                    </WithTooltip>
                  ) : null}
                </a>
                {creatorProfile.reputation ? (
                  <div className="flex items-start gap-1 text-sm text-muted" aria-label="Creator rating">
                    <Star pack="filled" className="mt-0.5 size-4 shrink-0" />
                    <span className="min-w-0 text-balance">
                      {`${creatorProfile.reputation.average} from ${creatorProfile.reputation.count} verified ${creatorProfile.reputation.count === 1 ? "review" : "reviews"} across ${creatorProfile.reputation.products_count} products`}
                    </span>
                  </div>
                ) : null}
              </div>
            </div>
            {isDesktop ? null : headerButtons}
          </div>
          {!hideSubscribeForm ? (
            <div className="flex items-center gap-3 border-t border-border p-4 lg:border-0 lg:p-0">
              <FollowForm creatorProfile={creatorProfile} />
            </div>
          ) : null}
          {isDesktop ? headerButtons : null}
        </div>
      </header>
      <main className="flex flex-1 flex-col">
        {children}
        <PoweredByFooter
          className="mx-auto w-full max-w-6xl"
          currencySelector={currencySelector}
          shownCurrency={shownCurrency}
        />
      </main>
    </div>
  );
};
