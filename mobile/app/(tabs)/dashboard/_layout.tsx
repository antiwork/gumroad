import { TabStack } from "@/components/tab-stack";
import { useActiveAccountTitle } from "@/components/use-active-account-title";
import { useExportAllSalesAction } from "@/components/use-export-all-sales-action";

export default function DashboardLayout() {
  return <TabStack title={useActiveAccountTitle("Dashboard")} largeTitle={false} action={useExportAllSalesAction()} />;
}
