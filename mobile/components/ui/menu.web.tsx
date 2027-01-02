import { LineIcon } from "@/components/icon";
import { Text } from "@/components/ui/text";
import { cn } from "@/lib/utils";
import type { MenuAction, MenuComponentProps, MenuComponentRef } from "@expo/ui/community/menu";
import { type Ref, useImperativeHandle, useRef } from "react";
import { Pressable } from "react-native";

const GAP = 4;

const MenuItems = ({ actions, onPress }: { actions: MenuAction[]; onPress: (action: MenuAction) => void }) =>
  actions.map((action) => {
    if (action.subactions && action.displayInline) {
      return (
        <div key={action.title} role="group" aria-label={action.title} className="my-2 border-y border-separator py-2">
          <MenuItems actions={action.subactions} onPress={onPress} />
        </div>
      );
    }
    if (action.subactions) {
      return (
        <details key={action.title} className="group">
          <summary className="flex min-h-11 cursor-pointer list-none items-center gap-3 px-4 py-2 hover:bg-secondary">
            <LineIcon name="chevron-right" size={20} className="text-foreground group-open:rotate-90" />
            <Text className="flex-1">{action.title}</Text>
          </summary>
          <MenuItems actions={action.subactions} onPress={onPress} />
        </details>
      );
    }
    return (
      <Pressable
        key={action.id ?? action.title}
        role={action.state ? "checkbox" : "button"}
        aria-checked={action.state ? action.state === "on" : undefined}
        disabled={action.attributes?.disabled}
        onPress={() => onPress(action)}
        className="min-h-11 flex-row items-center gap-3 px-4 py-2 hover:bg-secondary disabled:opacity-50"
      >
        {action.state ? (
          <LineIcon name="check" size={20} className={cn("text-foreground", action.state === "off" && "opacity-0")} />
        ) : null}
        <Text className={cn("flex-1", action.attributes?.destructive && "text-destructive")}>{action.title}</Text>
      </Pressable>
    );
  });

export const MenuView = ({
  ref,
  actions,
  children,
  onPressAction,
}: MenuComponentProps & { ref?: Ref<MenuComponentRef> }) => {
  const triggerRef = useRef<HTMLDivElement>(null);
  const menuRef = useRef<HTMLDialogElement>(null);

  useImperativeHandle(ref, () => ({
    show: () => {
      const trigger = triggerRef.current?.getBoundingClientRect();
      if (!menuRef.current || !trigger) return;
      menuRef.current.style.top = `${trigger.bottom + GAP}px`;
      menuRef.current.style.right = `${window.innerWidth - trigger.right}px`;
      menuRef.current.showModal();
    },
  }));

  const handlePress = (action: MenuAction) => {
    menuRef.current?.close();
    onPressAction?.({ nativeEvent: { event: action.id ?? action.title } });
  };

  return (
    <>
      <div ref={triggerRef}>{children}</div>
      <dialog
        ref={menuRef}
        onClick={({ target, currentTarget }) => {
          if (target === currentTarget) currentTarget.close();
        }}
        className="fixed bottom-auto left-auto m-0 max-h-96 min-w-64 rounded-surface bg-card py-2 shadow-md backdrop:bg-transparent"
      >
        <MenuItems actions={actions} onPress={handlePress} />
      </dialog>
    </>
  );
};
