import { LineIcon } from "@/components/icon";
import { PressableRow } from "@/components/ui/pressable-row";
import { Sheet, SheetContent, SheetHeader, SheetTitle } from "@/components/ui/sheet";
import { Text } from "@/components/ui/text";
import { cn } from "@/lib/utils";
import { useState } from "react";
import { FlatList } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

export type PurchaseAudioFile = {
  id: string;
  name?: string;
};

export const PurchaseAudioFiles = ({
  files,
  onPlay,
  activeResourceId,
}: {
  files: PurchaseAudioFile[];
  onPlay: (id: string) => void;
  activeResourceId: string | null;
}) => {
  const [open, setOpen] = useState(false);
  const { bottom } = useSafeAreaInsets();

  return (
    <>
      <PressableRow
        testID="purchase-audio-files"
        onPress={() => setOpen(true)}
        className="gap-2 border-t border-separator bg-body-bg px-4 py-4"
        accessibilityLabel={`${files.length} audio files`}
      >
        <LineIcon name="music-alt" size={20} className="text-foreground" />
        <Text className="flex-1 text-sm font-bold">
          {files.length} audio file{files.length === 1 ? "" : "s"}
        </Text>
        <LineIcon name="chevron-up" size={20} className="text-muted" />
      </PressableRow>
      <Sheet open={open} onOpenChange={setOpen}>
        <SheetHeader className="pb-0" onClose={() => setOpen(false)}>
          <SheetTitle>Audio files</SheetTitle>
        </SheetHeader>
        <SheetContent>
          <FlatList
            data={files}
            keyExtractor={(item) => item.id}
            contentContainerStyle={{ paddingBottom: bottom }}
            renderItem={({ item }) => {
              const isActive = item.id === activeResourceId;
              return (
                <PressableRow
                  testID={`purchase-audio-file-${item.id}`}
                  onPress={() => {
                    onPlay(item.id);
                    setOpen(false);
                  }}
                  className={cn("gap-3 px-4 py-4", isActive && "bg-secondary")}
                  accessibilityState={{ selected: isActive }}
                  accessibilityLabel={item.name ?? "Audio file"}
                >
                  <LineIcon name="music-alt" size={24} className="text-foreground" />
                  <Text className={cn("flex-1", isActive && "font-bold")} numberOfLines={2}>
                    {item.name ?? "Audio file"}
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
