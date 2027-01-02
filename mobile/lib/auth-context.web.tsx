import { showAlert } from "@/components/ui/alert.web";
import { assertDefined } from "@/lib/assert";
import type { AuthContextType } from "@/lib/auth-context";
import { env } from "@/lib/env";
import { request, requestAPI, SessionExpiredError, UnauthorizedError } from "@/lib/request";
import * as Sentry from "@sentry/react-native";
import { useQuery } from "@tanstack/react-query";
import { createContext, type ReactNode, useContext, useMemo } from "react";

// The browser signs in with the cookie of gumroad.com, which scripts cannot read. This word stands where the phone has
// its token, and no request sends it.
const COOKIE_SIGN_IN = "cookie";

const openSignIn = async () => {
  const { pathname, search } = window.location;
  window.location.assign(`${env.EXPO_PUBLIC_GUMROAD_URL}/login?next=${encodeURIComponent(pathname + search)}`);
};

const logout: AuthContextType["logout"] = async (options) => {
  try {
    if (options?.userInitiated) {
      const csrfToken = document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") ?? "";
      await fetch(`${env.EXPO_PUBLIC_GUMROAD_URL}/logout`, {
        method: "DELETE",
        headers: { "X-CSRF-Token": csrfToken },
        redirect: "manual",
      });
    }
    const session = await request<{ is_signed_in: boolean }>(`${env.EXPO_PUBLIC_GUMROAD_URL}/users/session_info`, {
      cache: "no-store",
    });
    if (session.is_signed_in === false) return openSignIn();
  } catch (error) {
    Sentry.captureException(error);
  }
  if (options?.userInitiated) showAlert("Couldn't log out", "Please try again.");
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
  const { data: isCreator, refetch } = useQuery({
    queryKey: ["creator-status"],
    queryFn: async () => {
      try {
        const { products } = await requestAPI<{ products: unknown[] }>("/mobile/analytics/products.json", {
          accessToken: COOKIE_SIGN_IN,
        });
        return products.length > 0;
      } catch (error) {
        if (!(error instanceof UnauthorizedError)) Sentry.captureException(error);
        throw error;
      }
    },
    retry: false,
  });

  const value = useMemo(
    () => ({
      ...browserSignIn,
      isCreator: isCreator ?? null,
      refreshCreatorStatus: async () => {
        await refetch();
      },
    }),
    [isCreator, refetch],
  );

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
};

export const useAuth = () => assertDefined(useContext(AuthContext));
