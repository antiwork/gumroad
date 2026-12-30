import { SalesTab } from "@/components/analytics/sales-tab";
import { TrafficTab } from "@/components/analytics/traffic-tab";
import { AnalyticsTimeRange } from "@/components/analytics/use-analytics-by-date";
import { GettingStartedPlaceholder } from "@/components/getting-started-placeholder";
import { NEW_PRODUCT_BUTTON_CLEARANCE } from "@/components/new-product-button";
import { TabScreen } from "@/components/tab-screen";
import { SegmentedControl } from "@/components/ui/segmented-control";
import { UnderlineTabs } from "@/components/ui/underline-tabs";
import { useHasBeenOpened } from "@/components/use-has-been-opened";
import { useAuth } from "@/lib/auth-context";
import { useEffect, useState } from "react";
import { ScrollView, View } from "react-native";

type AnalyticsTab = "sales" | "traffic";

const TABS: { label: string; value: AnalyticsTab }[] = [
  { label: "Sales", value: "sales" },
  { label: "Referrers", value: "traffic" },
];

const TIME_RANGES: { label: string; value: AnalyticsTimeRange }[] = [
  { label: "1D", value: "1d" },
  { label: "1W", value: "1w" },
  { label: "1M", value: "1m" },
  { label: "1Y", value: "1y" },
];

export default function Analytics() {
  const { isCreator, refreshCreatorStatus } = useAuth();
  const hasBeenOpened = useHasBeenOpened();
  const [activeTab, setActiveTab] = useState<AnalyticsTab>("sales");
  const [timeRange, setTimeRange] = useState<AnalyticsTimeRange>("1w");

  useEffect(() => {
    if (hasBeenOpened && isCreator === null) void refreshCreatorStatus();
  }, [hasBeenOpened, isCreator, refreshCreatorStatus]);

  return (
    <TabScreen>
      <ScrollView
        contentInsetAdjustmentBehavior="automatic"
        contentContainerStyle={{ paddingBottom: NEW_PRODUCT_BUTTON_CLEARANCE }}
        showsVerticalScrollIndicator={false}
      >
        {!hasBeenOpened ? null : isCreator === false ? (
          <GettingStartedPlaceholder message="You don't have any sales yet. Once you do, you'll see them here, along with powerful data that can help you see what's working, and what could be working better." />
        ) : (
          <>
            <UnderlineTabs options={TABS} value={activeTab} onChange={setActiveTab} />
            <View className="p-4">
              <SegmentedControl options={TIME_RANGES} value={timeRange} onChange={setTimeRange} />
            </View>
            {activeTab === "sales" ? <SalesTab timeRange={timeRange} /> : <TrafficTab timeRange={timeRange} />}
          </>
        )}
      </ScrollView>
    </TabScreen>
  );
}
