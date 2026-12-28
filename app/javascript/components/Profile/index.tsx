import { isEqual } from "lodash-es";
import * as React from "react";

import { ProfileLayoutName, Tab } from "$app/parsers/profile";
import { classNames } from "$app/utils/classNames";
import GuidGenerator from "$app/utils/guid_generator";

import AutoLink from "$app/components/AutoLink";
import { ProfileBanner } from "$app/components/Profile/Banner";
import { FollowUserFormBlock } from "$app/components/Profile/FollowUserForm";
import { Layout } from "$app/components/Profile/Layout";
import { useProfileLayout } from "$app/components/Profile/ProfileLayoutContext";
import { ProfileTabs } from "$app/components/Profile/ProfileTabs";
import {
  PageProps as SectionsProps,
  Section,
  SectionLayout,
  warmRichTextSection,
} from "$app/components/Profile/Sections";
import { Tab as UITab } from "$app/components/ui/Tabs";
import { useOriginalLocation } from "$app/components/useOriginalLocation";
import { useRefToLatest } from "$app/components/useRefToLatest";

export type ProfileProps = {
  tabs: Tab[];
  bio: string | null;
  banner_url?: string | null;
  profile_layout?: ProfileLayoutName;
};

export type Props = SectionsProps & ProfileProps;

export type TabWithId = Tab & { id: string };

const tabWithoutId = ({ id: _id, ...tab }: TabWithId): Tab => tab;

export const tabsWithoutIds = (tabs: TabWithId[]): Tab[] => tabs.map(tabWithoutId);

const sharedSectionCount = (tab: Tab, currentTab: TabWithId) => {
  const currentSectionIds = new Set(currentTab.sections);
  return tab.sections.filter((sectionId) => currentSectionIds.has(sectionId)).length;
};

const tabWithStableIds = (initial: Tab[], currentTabs: TabWithId[] = []) => {
  const usedTabIds = new Set<string>();
  const unusedTabs = () => currentTabs.filter((tab) => !usedTabIds.has(tab.id));

  return initial.map((tab) => {
    const exactMatch = unusedTabs().find((currentTab) => isEqual(tabWithoutId(currentTab), tab));
    const sectionMatch =
      exactMatch ??
      (tab.sections.length
        ? unusedTabs()
            .map((currentTab) => ({ tab: currentTab, sharedSections: sharedSectionCount(tab, currentTab) }))
            .filter(({ sharedSections }) => sharedSections > 0)
            .sort((a, b) => b.sharedSections - a.sharedSections)[0]?.tab
        : unusedTabs().find((currentTab) => currentTab.sections.length === 0 && currentTab.name === tab.name));
    const id = sectionMatch?.id ?? GuidGenerator.generate();
    usedTabIds.add(id);
    return { ...tab, id };
  });
};

export function useTabs(initial: Tab[]) {
  const [tabs, setTabs] = React.useState(() => tabWithStableIds(initial));

  const location = new URL(useOriginalLocation());
  const urlSection = React.useRef(location.searchParams.get("section"));
  const [selectedTabId, setSelectedTabId] = React.useState(
    (tabs.find((tab) => tab.sections.includes(urlSection.current ?? "")) ?? tabs[0])?.id,
  );
  // Tab changes are transitions, so the current tab stays up while a lazy section loads.
  const setSelectedTab = (tab: TabWithId) => {
    React.startTransition(() => setSelectedTabId(tab.id));
    const section = tab.sections[0];
    const location = new URL(window.location.href);
    if (!section || section === location.searchParams.get("section")) return;
    location.searchParams.set("section", section);
    window.history.pushState(null, "", location.toString());
  };

  const tabsRef = useRefToLatest(tabs);
  React.useEffect(() => {
    setTabs((currentTabs) => {
      if (
        isEqual(
          currentTabs.map(({ id: _id, ...tab }) => tab),
          initial,
        )
      )
        return currentTabs;

      return tabWithStableIds(initial, currentTabs);
    });
  }, [initial]);

  React.useEffect(() => {
    if (selectedTabId && tabs.some((tab) => tab.id === selectedTabId)) return;
    setSelectedTabId(tabs[0]?.id);
  }, [selectedTabId, tabs]);

  React.useEffect(() => {
    const listener = () => {
      const tabs = tabsRef.current;
      const section = new URL(window.location.href).searchParams.get("section");
      if (section === urlSection.current) return;
      urlSection.current = section;
      const tab = section ? tabs.find((tab) => tab.sections.includes(urlSection.current ?? "")) : tabs[0];
      if (tab) React.startTransition(() => setSelectedTabId(tab.id));
    };
    window.addEventListener("popstate", listener);
    return () => window.removeEventListener("popstate", listener);
  }, []);

  return { tabs, setTabs, selectedTab: tabs.find((tab) => tab.id === selectedTabId) ?? tabs[0], setSelectedTab };
}

const PublicProfile = (props: Props) => {
  const layout = useProfileLayout();
  const isClassic = layout === "classic";
  const bio = isClassic ? props.bio : null;
  const { tabs, selectedTab, setSelectedTab } = useTabs(props.tabs);
  const sections = selectedTab?.sections.flatMap((id) => props.sections.find((section) => section.id === id) ?? []);
  // Fetched now, a rich text section on another tab is ready before the visitor switches to it.
  React.useEffect(() => {
    if (props.sections.some((section) => section.type === "SellerProfileRichTextSection")) warmRichTextSection();
  }, [props.sections]);

  return (
    <>
      {isClassic && props.banner_url ? <ProfileBanner url={props.banner_url} /> : null}
      {bio || props.tabs.length > 1 ? (
        <header className={classNames("border-b border-border px-4 py-8", layout === "sidebar" && "lg:pr-0 lg:pl-8")}>
          {/* The gutter sits outside the capped grid, as SectionLayout does below, so the bio and
              the tabs track the sections' left edge at every width. */}
          <div className="mx-auto grid w-full max-w-6xl grid-cols-1 gap-4">
            {bio ? (
              /*
                The bio is regular prose, so it renders as a paragraph at normal body size. It used
                to be the page's h1, which meant a normal multi-sentence bio was displayed at
                headline size with no way for the creator to make it smaller. The creator's name is
                already shown in the navigation header above, so it is not repeated here.
              */
              <p className="whitespace-pre-line">
                <AutoLink text={bio} />
              </p>
            ) : null}
            {props.tabs.length > 1 ? (
              <ProfileTabs>
                {tabs.map((tab) => (
                  <UITab key={tab.id} isSelected={tab === selectedTab} onClick={() => setSelectedTab(tab)}>
                    {tab.name}
                  </UITab>
                ))}
              </ProfileTabs>
            ) : null}
          </div>
        </header>
      ) : null}
      {sections?.length ? (
        sections.map((section) => <Section key={section.id} section={section} {...props} />)
      ) : (
        <SectionLayout className="grid flex-1">
          <FollowUserFormBlock creatorProfile={props.creator_profile} />
        </SectionLayout>
      )}
    </>
  );
};

export const Profile = (props: Props) => (
  <Layout
    creatorProfile={props.creator_profile}
    hideFollowForm={!props.sections.length}
    currencySelector
    layout={props.profile_layout ?? "classic"}
    bio={props.bio}
    bannerUrl={props.banner_url}
  >
    <PublicProfile {...props} />
  </Layout>
);
