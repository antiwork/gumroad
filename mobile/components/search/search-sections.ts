import { type LineIconName } from "@/components/icon";
import { Platform } from "react-native";

export type SearchSectionId = "products" | "sales" | "library";
export type SearchScope = "all" | SearchSectionId;

interface SearchSection {
  id: SearchSectionId;
  title: string;
  icon: LineIconName;
  description: string;
  placeholder: string;
}

export const SEARCH_SECTIONS: SearchSection[] = [
  {
    id: "products",
    title: "Products",
    icon: "package",
    description: "Find a product by name",
    placeholder: "Search products",
  },
  {
    id: "sales",
    title: "Sales",
    icon: "dollar-circle",
    description: "Find a sale by buyer name or email",
    placeholder: "Search sales",
  },
  {
    id: "library",
    title: "Library",
    icon: "book-library",
    description: "Find something you bought",
    placeholder: "Search library",
  },
];

export const searchPlaceholder = (scope: SearchScope) =>
  SEARCH_SECTIONS.find((section) => section.id === scope)?.placeholder ?? "Search";

export const searchSectionsFor = (isCreator: boolean | null) => {
  const showSellerSections = isCreator ?? Platform.OS !== "web";
  return showSellerSections ? SEARCH_SECTIONS : SEARCH_SECTIONS.filter((section) => section.id === "library");
};
