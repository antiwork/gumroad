import { TextClassContext } from "@/components/ui/text";
import { cn } from "@/lib/utils";
import { cva, type VariantProps } from "class-variance-authority";
import { Pressable, type PressableProps } from "react-native";

const SMALL_BUTTON_HIT_SLOP = 6;

const buttonVariants = cva(
  "shrink-0 flex-row items-center justify-center rounded-full active:opacity-60 disabled:opacity-50",
  {
    variants: {
      variant: {
        primary: "bg-accent",
        secondary: "bg-secondary",
        destructive: "bg-destructive/15",
        plain: "",
      },
      size: {
        // min-h, not a fixed h: a label scaled up by the system text size grows the button instead of clipping
        default: "min-h-12 gap-2 px-5 py-2.5",
        sm: "min-h-9 gap-1.5 px-3.5 py-1.5",
      },
    },
    defaultVariants: { variant: "secondary", size: "default" },
  },
);

const buttonTextVariants = cva("text-center font-bold", {
  variants: {
    variant: {
      primary: "text-accent-foreground",
      secondary: "text-foreground",
      destructive: "text-destructive",
      plain: "text-foreground",
    },
    size: {
      default: "text-base",
      sm: "text-sm",
    },
  },
  defaultVariants: { variant: "secondary", size: "default" },
});

export const Button = ({
  className,
  variant,
  size,
  ...props
}: PressableProps & VariantProps<typeof buttonVariants>) => (
  <TextClassContext.Provider value={buttonTextVariants({ variant, size })}>
    <Pressable
      role="button"
      hitSlop={size === "sm" ? SMALL_BUTTON_HIT_SLOP : undefined}
      className={cn(buttonVariants({ variant, size }), className)}
      {...props}
    />
  </TextClassContext.Provider>
);
