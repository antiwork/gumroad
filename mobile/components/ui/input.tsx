import { cn } from "@/lib/utils";
import { type ComponentProps } from "react";
import { Platform, TextInput } from "react-native";
import { useCSSVariable } from "uniwind";

export const Input = ({ row = false, className, ...props }: ComponentProps<typeof TextInput> & { row?: boolean }) => {
  const [muted, foreground] = useCSSVariable(["--color-muted", "--color-foreground"]) as string[];

  return (
    <TextInput
      placeholderTextColor={muted}
      cursorColor={foreground}
      // Android paints this colour as the selection itself, so only iOS gets it.
      selectionColor={Platform.OS === "ios" ? foreground : undefined}
      className={cn(
        "min-h-12 px-4 py-3 font-sans text-base text-foreground",
        row ? "py-4" : "rounded-media bg-secondary",
        className,
      )}
      {...props}
    />
  );
};
