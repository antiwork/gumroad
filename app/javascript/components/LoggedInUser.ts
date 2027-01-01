import * as React from "react";

import { assert } from "$app/utils/assert";
import { cast } from "$app/utils/cast";

export type TeamMembership = {
  id: string;
  seller_name: string;
  seller_avatar_url: string;
  has_some_read_only_access: boolean;
  is_selected: boolean;
};

type Policies = {
  affiliate_requests_onboarding_form: {
    update: boolean;
  };
  direct_affiliate: {
    create: boolean;
    update: boolean;
  };
  collaborator: {
    create: boolean;
    update: boolean;
  };
  product: {
    create: boolean;
  };
  product_review_response: {
    update: boolean;
  };
  balance: {
    index: boolean;
    export: boolean;
  };
  checkout_offer_code: {
    create: boolean;
  };
  checkout_form: {
    update: boolean;
  };
  upsell: {
    create: boolean;
  };
  settings_payments_user: {
    show: boolean;
  };
  settings_main_user: {
    update_username: boolean;
  };
  settings_profile: {
    manage_social_connections: boolean;
    update: boolean;
  };
  settings_third_party_analytics_user: {
    update: boolean;
  };
  installment: {
    create: boolean;
  };
  workflow: {
    create: boolean;
  };
  utm_link: {
    index: boolean;
  };
  community: {
    index: boolean;
  };
  churn: {
    show: boolean;
  };
  page: {
    index: boolean;
    create: boolean;
  };
};

export type LoggedInUser = {
  id: string;
  email: string | null;
  name: string | null;
  avatarUrl: string;
  confirmed: boolean;
  teamMemberships: TeamMembership[];
  canCreateBrandAccount: boolean;
  hasPayoutSetupToPort: boolean;
  canPortBankPayoutSetup: boolean;
  willCopyBankPayout: boolean;
  policies: Policies;
  /**
   * Dashboard nav destinations this user has earned (see DashboardNav). Anything not listed here and
   * not in the core set renders under "Everything else" until they use it.
   */
  promotedNavItems: string[];
  /**
   * This is a temporary feature flag to enable lazy loading for offscreen images on discover page
   * It should be removed once lazy loading is fully rolled out.
   */
  lazyLoadOffscreenDiscoverImages: boolean;
  /** The dashboard's horizontal header, on trial beside the sidebar (the dashboard_header_nav flag). */
  headerNav: boolean;
  /**
   * What is kept of the top bar trial (the dashboard_omnibar flag): the phone bar with the wordmark
   * and a create menu, and the one-step "Getting started" guide on Home.
   */
  dashboardTrial?: boolean;
  /** Library and Discover lead the nav of an account that only buys (the buyer_nav flag). */
  buyerNav?: boolean;
  /** AI assistants the user has connected to Gumroad that the search bar can hand a question to. */
  askAgents?: AskAgent[];
};
export type AskAgent = "claude" | "chatgpt";

const Context = React.createContext<LoggedInUser | null | undefined>(undefined);

export const parseLoggedInUser = (data: unknown): LoggedInUser | null => {
  const parsed = cast<{
    id: string;
    email: string | null;
    name: string | null;
    avatar_url: string;
    team_memberships: TeamMembership[];
    can_create_brand_account: boolean;
    has_payout_setup_to_port: boolean;
    can_port_bank_payout_setup: boolean;
    will_copy_bank_payout: boolean;
    policies: Policies;
    promoted_nav_items: string[];
    confirmed: boolean;
    lazy_load_offscreen_discover_images: boolean;
    header_nav: boolean;
    dashboard_trial?: boolean;
    buyer_nav?: boolean;
    ask_agents?: AskAgent[];
  } | null>(data);
  if (parsed == null) return null;
  return {
    id: parsed.id,
    email: parsed.email,
    name: parsed.name,
    avatarUrl: parsed.avatar_url,
    confirmed: parsed.confirmed,
    teamMemberships: parsed.team_memberships,
    canCreateBrandAccount: parsed.can_create_brand_account,
    hasPayoutSetupToPort: parsed.has_payout_setup_to_port,
    canPortBankPayoutSetup: parsed.can_port_bank_payout_setup,
    willCopyBankPayout: parsed.will_copy_bank_payout,
    policies: parsed.policies,
    promotedNavItems: parsed.promoted_nav_items,
    lazyLoadOffscreenDiscoverImages: parsed.lazy_load_offscreen_discover_images,
    headerNav: parsed.header_nav,
    dashboardTrial: parsed.dashboard_trial ?? false,
    buyerNav: parsed.buyer_nav ?? false,
    askAgents: parsed.ask_agents ?? [],
  };
};

// For a component that also renders with no provider around it (a page header in a test or an embed).
export const useDashboardTrial = (): boolean => !!React.useContext(Context)?.dashboardTrial;

export const useLoggedInUser = (): LoggedInUser | null => {
  const value = React.useContext(Context);
  assert(value !== undefined, "Cannot read logged-in user, make sure LoggedInUserProvider is used");
  return value;
};

export const LoggedInUserProvider = Context.Provider;
