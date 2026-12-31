import { TabStack } from "@/components/tab-stack";
import { useExportAllSalesAction } from "@/components/use-export-all-sales-action";

export default function AnalyticsLayout() {
  return <TabStack grouped title="Analytics" action={useExportAllSalesAction()} />;
}
