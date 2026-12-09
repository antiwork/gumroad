export type SettingPage =
  | "main"
  | "profile"
  | "team"
  | "payments"
  | "billing"
  | "authorized_applications"
  | "password"
  | "social_connections"
  | "third_party_analytics"
  | "advanced";

export const settingTitles = {
  main: "Settings",
  profile: "Profile",
  team: "Team",
  payments: "Payments",
  billing: "Billing",
  authorized_applications: "Applications",
  password: "Password and authentication",
  social_connections: "Social connections",
  third_party_analytics: "Third-party analytics",
  advanced: "Advanced",
};

export const settingPaths: Record<SettingPage, () => string> = {
  main: () => Routes.settings_main_path(),
  profile: () => Routes.settings_profile_path(),
  team: () => Routes.settings_team_path(),
  payments: () => Routes.settings_payments_path(),
  billing: () => Routes.settings_billing_path(),
  authorized_applications: () => Routes.settings_authorized_applications_path(),
  password: () => Routes.settings_password_path(),
  social_connections: () => Routes.settings_social_connections_path(),
  third_party_analytics: () => Routes.settings_third_party_analytics_path(),
  advanced: () => Routes.settings_advanced_path(),
};
