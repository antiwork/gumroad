import { TextClassContext } from "@/components/ui/text";
import { cn } from "@/lib/utils";
import { View, type ViewProps } from "react-native";

export const Badge = ({ destructive = false, className, ...props }: ViewProps & { destructive?: boolean }) => (
  <TextClassContext.Provider value={destructive ? "text-xs text-destructive" : "text-xs"}>
    <View
      className={cn(
        "shrink-0 flex-row items-center rounded-full px-2 py-0.5",
        destructive ? "bg-destructive/15" : "bg-secondary",
        className,
      )}
      {...props}
    />
  </TextClassContext.Provider>
);
