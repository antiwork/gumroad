import { SettingsRow } from "@/components/settings/settings-row";
import { webPage, type WebPageId } from "@/lib/web-pages";
import { useRouter } from "expo-router";

export const WebPageRow = ({ id }: { id: WebPageId }) => {
  const router = useRouter();
  const { title, icon } = webPage(id);

  return (
    <SettingsRow
      icon={icon}
      label={title}
      opens="screen"
      onPress={() => router.push({ pathname: "/web/[page]", params: { page: id } })}
    />
  );
};
