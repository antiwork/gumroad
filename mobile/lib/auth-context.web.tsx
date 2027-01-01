import { assertDefined } from "@/lib/assert";
import type { AuthContextType } from "@/lib/auth-context";
import { env } from "@/lib/env";
import { requestAPI, SessionExpiredError, UnauthorizedError } from "@/lib/request";
import * as Sentry from "@sentry/react-native";
import { createContext, type ReactNode, useContext, useMemo, useState } from "react";

// The browser signs in with the cookie of gumroad.com, which scripts cannot read. This word stands where the phone has
// its token, and no request sends it.
const COOKIE_SIGN_IN = "cookie";

const openSignIn = async () => {
  const { pathname, search } = window.location;
  window.location.assign(`${env.EXPO_PUBLIC_GUMROAD_URL}/login?next=${encodeURIComponent(pathname + search)}`);
};

const logout = async () => {
  const csrfToken = document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") ?? "";
  await fetch(`${env.EXPO_PUBLIC_GUMROAD_URL}/logout`, {
    method: "DELETE",
    headers: { "X-CSRF-Token": csrfToken },
    redirect: "manual",
  });
  await openSignIn();
};

const browserSignIn: Omit<AuthContextType, "isCreator" | "refreshCreatorStatus"> = {
  isAuthenticated: true,
  isLoading: false,
  accessToken: COOKIE_SIGN_IN,
  login: openSignIn,
  logout,
  refreshToken: async () => {
    throw new SessionExpiredError("The browser is not signed in");
  },
  accounts: [],
  activeAccountId: null,
  isSwitchingAccount: false,
  switchAccount: async () => false,
  refreshAccounts: async () => undefined,
  getActiveAccountId: () => null,
};

const AuthContext = createContext<AuthContextType | undefined>(undefined);

export const AuthProvider = ({ children }: { children: ReactNode }) => {
  const [isCreator, setIsCreator] = useState<boolean | null>(null);

  const value = useMemo(
    () => ({
      ...browserSignIn,
      isCreator,
      refreshCreatorStatus: async () => {
        try {
          const { products } = await requestAPI<{ products: unknown[] }>("/mobile/analytics/products.json", {
            accessToken: COOKIE_SIGN_IN,
          });
          setIsCreator(products.length > 0);
        } catch (error) {
          if (!(error instanceof UnauthorizedError)) Sentry.captureException(error);
        }
      },
    }),
    [isCreator],
  );

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
};

export const useAuth = () => assertDefined(useContext(AuthContext));
