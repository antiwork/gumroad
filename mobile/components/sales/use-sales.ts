import { SalePurchase } from "@/components/dashboard/use-sales-analytics";
import { assertDefined } from "@/lib/assert";
import { useAuth } from "@/lib/auth-context";
import { requestAPI, UnauthorizedError } from "@/lib/request";
import { keepPreviousData, useInfiniteQuery } from "@tanstack/react-query";
import { useEffect, useMemo } from "react";

interface SalesResponse {
  success: boolean;
  purchases: SalePurchase[];
  pagination: {
    count: number;
    page: number;
    pages: number;
    next: number | null;
  };
}

export const buildSalesPath = (page: number, query: string) =>
  `mobile/sales.json?page=${page}${query ? `&query=${encodeURIComponent(query)}` : ""}`;

export const useSales = (searchText: string, enabled = true) => {
  const { accessToken, logout, isLoading: isAuthLoading } = useAuth();

  const query = useInfiniteQuery<SalesResponse, Error>({
    queryKey: ["sales", searchText],
    queryFn: ({ pageParam }) =>
      requestAPI<SalesResponse>(buildSalesPath(pageParam as number, searchText), {
        accessToken: assertDefined(accessToken),
      }),
    initialPageParam: 1,
    getNextPageParam: (lastPage) => lastPage.pagination.next ?? undefined,
    enabled: !!accessToken && enabled,
    placeholderData: keepPreviousData,
  });

  const sales = useMemo(() => query.data?.pages.flatMap((page) => page.purchases) ?? [], [query.data]);
  const totalCount = query.data?.pages[0]?.pagination.count ?? 0;

  useEffect(() => {
    if ((!isAuthLoading && !accessToken) || query.error instanceof UnauthorizedError) logout();
  }, [isAuthLoading, accessToken, query.error, logout]);

  return { ...query, sales, totalCount };
};
