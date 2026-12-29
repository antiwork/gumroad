import { LineIcon, LineIconName } from "@/components/icon";
import { PressableRow } from "@/components/ui/pressable-row";
import { Sheet, SheetContent, SheetHeader, SheetTitle } from "@/components/ui/sheet";
import { Text } from "@/components/ui/text";
import { cn } from "@/lib/utils";
import { useState } from "react";
import { FlatList, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

export type TocPage = {
  page_id: string;
  title: string | null;
  icon: PageIconType;
};

type PageIconType = "license-key" | "text-only" | "video-file" | "music-file" | "mixed-files";

const PAGE_ICON_COMPONENTS: Record<PageIconType, LineIconName> = {
  "license-key": "key",
  "text-only": "file-detail",
  "video-file": "movie-play",
  "music-file": "music-alt",
  "mixed-files": "file-detail",
};

export const ContentPageNav = ({
  pages,
  activePageIndex,
  onPageChange,
}: {
  pages: TocPage[];
  activePageIndex: number;
  onPageChange: (index: number) => void;
}) => {
  const [sheetOpen, setSheetOpen] = useState(false);
  const { bottom } = useSafeAreaInsets();
  const safeIndex = Math.max(0, Math.min(activePageIndex, pages.length - 1));
  const hasPrevious = safeIndex > 0;
  const hasNext = safeIndex < pages.length - 1;

  return (
    <>
      <View className="flex-row items-center border-t border-separator bg-body-bg">
        <PressableRow
          accessibilityHint="Opens the table of contents"
          onPress={() => setSheetOpen(true)}
          className="flex-1 gap-2 px-4 py-4"
        >
          <LineIcon name="list-ul" size={20} className="text-foreground" />
          <Text className="shrink text-sm font-bold" numberOfLines={1}>
            {pages[safeIndex]?.title ?? "Untitled"}
          </Text>
        </PressableRow>

        <PressableRow onPress={() => onPageChange(safeIndex - 1)} disabled={!hasPrevious} className="gap-1 px-3 py-4">
          <LineIcon name="chevron-left" size={20} className="text-foreground" />
          <Text className="text-sm">Previous</Text>
        </PressableRow>

        <PressableRow onPress={() => onPageChange(safeIndex + 1)} disabled={!hasNext} className="gap-1 px-3 py-4">
          <Text className="text-sm">Next</Text>
          <LineIcon name="chevron-right" size={20} className="text-foreground" />
        </PressableRow>
      </View>

      <Sheet open={sheetOpen} onOpenChange={setSheetOpen}>
        <SheetHeader className="pb-0" onClose={() => setSheetOpen(false)}>
          <SheetTitle>Table of contents</SheetTitle>
        </SheetHeader>
        <SheetContent>
          <FlatList
            data={pages}
            keyExtractor={(item) => item.page_id}
            contentContainerStyle={{ paddingBottom: bottom }}
            renderItem={({ item, index }) => {
              const isActive = index === safeIndex;
              return (
                <PressableRow
                  accessibilityState={{ selected: isActive }}
                  onPress={() => {
                    onPageChange(index);
                    setSheetOpen(false);
                  }}
                  className={cn("gap-3 px-4 py-4", isActive && "bg-secondary")}
                >
                  <LineIcon
                    name={PAGE_ICON_COMPONENTS[item.icon] ?? "file-detail"}
                    size={24}
                    className="text-foreground"
                  />
                  <Text className={cn("flex-1", isActive && "font-bold")} numberOfLines={2}>
                    {item.title ?? "Untitled"}
                  </Text>
                </PressableRow>
              );
            }}
          />
        </SheetContent>
      </Sheet>
    </>
  );
};
