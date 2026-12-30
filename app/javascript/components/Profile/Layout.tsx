import { Pencil, Star, TwitterX, Youtube } from "@boxicons/react";
import * as React from "react";

import { CreatorProfile, ProfileLayoutName } from "$app/parsers/profile";
import { hasCartItems } from "$app/utils/cart";
import { classNames } from "$app/utils/classNames";

import AutoLink from "$app/components/AutoLink";
import { NavigationButton } from "$app/components/Button";
import { CartNavigationButton } from "$app/components/Checkout/CartNavigationButton";
import { useCartItemsCount } from "$app/components/Checkout/useCartItemsCount";
import { useAppDomain } from "$app/components/DomainSettings";
import { PoweredByFooter } from "$app/components/PoweredByFooter";
import { TopCreatorBadge } from "$app/components/Product/AuthorByline";
import { ProfileBanner } from "$app/components/Profile/Banner";
import { FollowForm } from "$app/components/Profile/FollowForm";
import { ProfileLayoutContext } from "$app/components/Profile/ProfileLayoutContext";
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
  // Only the profile's home page sets these. Every layout but "classic" draws the banner and the bio
  // next to the name itself; in "classic" they belong to the page below the header.
  layout?: ProfileLayoutName;
  bio?: string | null;
  bannerUrl?: string | null | undefined;
  children?: React.ReactNode;
};

export const Layout = ({
  creatorProfile,
  hideFollowForm,
  currencySelector,
  shownCurrency,
  layout = "classic",
  bio,
  bannerUrl,
  children,
}: LayoutProps) => {
  const cartItemsCount = useCartItemsCount();
  const appDomain = useAppDomain();
  const isDesktop = useIsAboveBreakpoint("lg");
  const hideSubscribeForm = hideFollowForm || Boolean(creatorProfile.hide_follow_form);
  const youtubeChannelId = creatorProfile.youtube_channel_id;

  const headerButtons =
    creatorProfile.can_edit || creatorProfile.twitter_handle || youtubeChannelId || hasCartItems(cartItemsCount) ? (
      <div
        className={classNames(
          "flex max-w-full shrink-0 flex-wrap items-center gap-2",
          layout === "classic" && "lg:ml-auto lg:flex-nowrap lg:gap-3",
        )}
      >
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

  const verifiedBadge = creatorProfile.is_verified ? (
    <WithTooltip tip="Top creator" position="bottom" className="shrink-0">
      <TopCreatorBadge />
    </WithTooltip>
  ) : null;

  const reputation = creatorProfile.reputation ? (
    <div className="flex items-start gap-1 text-sm text-muted" aria-label="Creator rating">
      <Star pack="filled" className="mt-0.5 size-4 shrink-0" />
      <span className="min-w-0 text-balance">
        {`${creatorProfile.reputation.average} from ${creatorProfile.reputation.count} verified ${creatorProfile.reputation.count === 1 ? "review" : "reviews"} across ${creatorProfile.reputation.products_count} products`}
      </span>
    </div>
  ) : null;

  if (layout !== "classic") {
    const isSidebar = layout === "sidebar";
    const name = (
      <h1 className="flex max-w-full min-w-0 items-center gap-2 text-2xl lg:text-3xl">
        <span className="min-w-0 break-words">{creatorProfile.name}</span>
        {verifiedBadge}
      </h1>
    );
    const bioText = bio ? (
      <p className={classNames("max-w-full break-words whitespace-pre-line", !isSidebar && "text-balance")}>
        <AutoLink text={bio} />
      </p>
    ) : null;
    const footer = (
      <PoweredByFooter
        className="mx-auto w-full max-w-6xl"
        currencySelector={currencySelector}
        shownCurrency={shownCurrency}
      />
    );

    return (
      <ProfileLayoutContext.Provider value={layout}>
        <div className="flex min-h-screen flex-col">
          {bannerUrl ? <ProfileBanner url={bannerUrl} /> : null}
          {isSidebar ? (
            <>
              <div className="flex flex-1 flex-col lg:border-b lg:border-border lg:px-4">
                <div className="mx-auto w-full max-w-6xl flex-1 lg:grid lg:grid-cols-[18rem_minmax(0,1fr)]">
                  <div className="border-b border-border lg:border-r lg:border-b-0">
                    <header className="grid gap-4 px-4 py-8 lg:sticky lg:top-0 lg:max-h-screen lg:gap-6 lg:overflow-y-auto lg:py-10 lg:pr-8 lg:pl-0">
                      <div className="flex min-w-0 items-center gap-4 lg:flex-col lg:items-start">
                        {creatorProfile.avatar_url ? (
                          <Avatar
                            className="w-20 object-cover lg:w-32"
                            src={creatorProfile.avatar_url}
                            alt="Profile Picture"
                          />
                        ) : null}
                        <div className="grid min-w-0 gap-2">
                          {name}
                          {reputation}
                        </div>
                      </div>
                      {bioText}
                      {hideSubscribeForm ? null : <FollowForm creatorProfile={creatorProfile} />}
                      {headerButtons}
                    </header>
                  </div>
                  <main className="flex min-w-0 flex-col">{children}</main>
                </div>
              </div>
              {footer}
            </>
          ) : (
            <>
              <header className="px-4 py-8 lg:pt-12">
                <div className="mx-auto flex max-w-2xl flex-col items-center gap-4 text-center">
                  {creatorProfile.avatar_url ? (
                    <Avatar
                      className={classNames(
                        "w-28 object-cover lg:w-36",
                        // The picture sits across the banner's lower edge, on a ring of the page color.
                        bannerUrl && "relative -mt-20 ring-4 ring-background lg:-mt-28",
                      )}
                      src={creatorProfile.avatar_url}
                      alt="Profile Picture"
                    />
                  ) : null}
                  {name}
                  {reputation}
                  {bioText}
                  {hideSubscribeForm ? null : (
                    <div className="flex w-full max-w-md">
                      <FollowForm creatorProfile={creatorProfile} />
                    </div>
                  )}
                  {headerButtons}
                </div>
              </header>
              <main className="flex flex-1 flex-col">
                {children}
                {footer}
              </main>
            </>
          )}
        </div>
      </ProfileLayoutContext.Provider>
    );
  }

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
                  {verifiedBadge}
                </a>
                {reputation}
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
