import { ApiFilters } from "@/components/library/use-purchases";
import { useMemo, useState } from "react";

export type SortOption = "date-desc" | "date-asc";

export interface UseLibraryFiltersReturn {
  selectedCreators: Set<string>;
  showArchivedOnly: boolean;
  sortBy: SortOption;
  setSortBy: (sort: SortOption) => void;
  hasActiveFilters: boolean;
  apiFilters: ApiFilters;
  handleCreatorToggle: (creatorId: string) => void;
  handleSelectAllCreators: () => void;
  handleClearFilters: () => void;
  handleToggleArchived: () => void;
}

export const useLibraryFilters = (): UseLibraryFiltersReturn => {
  const [selectedCreators, setSelectedCreators] = useState<Set<string>>(new Set());
  const [showArchivedOnly, setShowArchivedOnly] = useState(false);
  const [sortBy, setSortBy] = useState<SortOption>("date-desc");

  const apiFilters = useMemo((): ApiFilters => {
    const filters: ApiFilters = { order: sortBy };
    if (selectedCreators.size > 0) filters.seller = Array.from(selectedCreators);
    filters.archived = showArchivedOnly;
    return filters;
  }, [selectedCreators, showArchivedOnly, sortBy]);

  const hasActiveFilters = selectedCreators.size > 0 || showArchivedOnly;

  const handleCreatorToggle = (creatorId: string) => {
    setSelectedCreators((prev) => {
      const next = new Set(prev);
      if (next.has(creatorId)) {
        next.delete(creatorId);
      } else {
        next.add(creatorId);
      }
      return next;
    });
  };

  const handleSelectAllCreators = () => {
    setSelectedCreators(new Set());
  };

  const handleClearFilters = () => {
    setSelectedCreators(new Set());
    setShowArchivedOnly(false);
  };

  const handleToggleArchived = () => {
    setShowArchivedOnly((prev) => !prev);
  };

  return {
    selectedCreators,
    showArchivedOnly,
    sortBy,
    setSortBy,
    hasActiveFilters,
    apiFilters,
    handleCreatorToggle,
    handleSelectAllCreators,
    handleClearFilters,
    handleToggleArchived,
  };
};
