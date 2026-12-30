import { type Purchase } from "@/components/library/use-purchases";
import { useRouter } from "expo-router";

export const useOpenPurchase = () => {
  const router = useRouter();

  return (purchase: Purchase) =>
    router.push({
      pathname: "/purchase/[token]",
      params: { token: purchase.url_redirect_token, urlRedirectExternalId: purchase.url_redirect_external_id },
    });
};
