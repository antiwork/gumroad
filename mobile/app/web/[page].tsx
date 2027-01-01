import { WebPageScreen } from "@/components/web-page-screen";
import { useAuth } from "@/lib/auth-context";
import { isPurchasePageId, isWebPageId, PURCHASE_PAGES, webPage } from "@/lib/web-pages";
import { Redirect, useLocalSearchParams } from "expo-router";

export default function WebPage() {
  const { page, id, email } = useLocalSearchParams<{ page: string; id?: string; email?: string }>();
  const { isLoading, isAuthenticated } = useAuth();

  // A link from outside the app can arrive before the person signs in.
  if (!isLoading && !isAuthenticated) return <Redirect href="/" />;
  if (isWebPageId(page)) {
    const { title, path, hasSave } = webPage(page);
    return <WebPageScreen title={title} path={path} hasSave={hasSave} />;
  }
  if (isPurchasePageId(page) && id) {
    const { title, path } = PURCHASE_PAGES[page];
    return <WebPageScreen title={title} path={path({ id, email: email ?? "" })} />;
  }
  return <Redirect href="/" />;
}
