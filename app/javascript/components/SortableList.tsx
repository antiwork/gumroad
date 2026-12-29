import cx from "classnames";
import * as React from "react";
import { ReactSortable as Sortable, ReactSortableProps } from "react-sortablejs";

import { RowDragHandle } from "$app/components/ui/Rows";

const IsBeingDraggedContext = React.createContext(false);
const useIsBeingDragged = () => React.useContext(IsBeingDraggedContext);

type Props = {
  currentOrder: string[];
  onReorder: (newIdOrder: string[]) => void;
  children: React.ReactNode;
  disabled?: boolean;
  group?: string | undefined;
  tag?: ReactSortableProps<string>["tag"];
  // Defaults to the `ReorderingHandle` marker. Override it when nesting sortables (e.g. pages whose
  // rows contain a nested sections list) so each level only grabs its own handle.
  handle?: string;
};
export const SortableList = ({
  currentOrder,
  onReorder,
  children,
  disabled = false,
  group,
  tag = "div",
  handle = "[aria-grabbed]",
}: Props) => {
  const [isBeingDragged, setIsBeingDragged] = React.useState<boolean>(false);

  return (
    <IsBeingDraggedContext.Provider value={isBeingDragged}>
      <Sortable
        disabled={disabled}
        group={group}
        list={currentOrder.map((id) => ({ id }))}
        setList={(items) => {
          const itemIds = items.map((i) => i.id);
          onReorder(itemIds);
        }}
        handle={handle}
        tag={tag}
        // The native touch drag image is placed wrong once an ancestor is scrolled or transformed.
        fallbackOnBody
        scrollSensitivity={150}
        swapThreshold={0.8}
        setData={(dataTransfer: DataTransfer, draggedElement: HTMLElement) => {
          const drawers = draggedElement.querySelectorAll<HTMLElement>(".drawer");
          for (const drawer of drawers) drawer.classList.add("hidden");
          dataTransfer.setDragImage(draggedElement, 0, 0);
        }}
        onStart={() => setIsBeingDragged(true)}
        onEnd={() => setIsBeingDragged(false)}
      >
        {children}
      </Sortable>
    </IsBeingDraggedContext.Provider>
  );
};

export const ReorderingHandle = ({ disabled = false }: { disabled?: boolean }) => {
  const rowIsBeingDragged = useIsBeingDragged();
  const [ref, setRef] = React.useState<null | HTMLDivElement>(null);
  const [grabbed, setGrabbed] = React.useState(false);

  React.useEffect(() => {
    const rowElement = ref?.closest("[role=treeitem]");
    setGrabbed(rowElement?.getAttribute("draggable") === "true");
  }, [rowIsBeingDragged]);

  return <RowDragHandle ref={setRef} aria-grabbed={grabbed} data-drag-handle draggable={!disabled} />;
};

export const Drawer = ({ className, children, ...rest }: React.HTMLAttributes<HTMLDivElement>) => {
  const shouldCollapseDrawer = useIsBeingDragged();
  if (shouldCollapseDrawer) return null;

  return (
    <div className={cx("drawer", "flex flex-col gap-4", className)} {...rest}>
      {children}
    </div>
  );
};
