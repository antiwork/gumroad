// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { LicenseDevice, LicenseDevices as LicenseDevicesData } from "$app/data/customers";
import { ResponseError } from "$app/utils/request";

import { LicenseDevices } from "$app/components/Audience/LicenseDevices";

const mocks = vi.hoisted(() => ({ getPage: vi.fn(), remove: vi.fn(), allowAgain: vi.fn(), showAlert: vi.fn() }));
vi.mock("$app/data/customers", () => ({
  getLicenseDevices: mocks.getPage,
  removeLicenseDevice: mocks.remove,
  allowLicenseDeviceAgain: mocks.allowAgain,
}));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: mocks.showAlert }));

afterEach(() => {
  cleanup();
  vi.resetAllMocks();
});

const device = (id: string, removed = false): LicenseDevice => ({
  id,
  name: `Device ${id}`,
  last_seen_at: "2027-01-02T10:00:00Z",
  removed,
});
const list = (items: LicenseDevice[], nextPage: number | null = null): LicenseDevicesData => ({
  limit: 2,
  count: items.filter((item) => !item.removed).length,
  next_page: nextPage,
  items,
});
const DevicesOfPage = ({ initial }: { initial: LicenseDevicesData }) => {
  const [devices, setDevices] = React.useState(initial);
  return (
    <LicenseDevices
      licenseId="license"
      devices={devices}
      onChange={setDevices}
      formatDate={(date) => date.toISOString().slice(0, 10)}
    />
  );
};
const renderDevices = (devices: LicenseDevicesData) => render(<DevicesOfPage initial={devices} />).container;
const click = async (name: string) => {
  fireEvent.click(screen.getByRole("button", { name }));
  await act(() => Promise.resolve());
};

describe("LicenseDevices", () => {
  it("removes a device and allows it again", async () => {
    const container = renderDevices(list([device("A"), device("B")]));
    expect(container.textContent).toContain("Devices2 of 2");
    expect(container.textContent).toContain("Device ALast used 2027-01-02");

    mocks.remove.mockResolvedValueOnce({ count: 1, device: device("B", true) });
    await click("Remove: Device B");
    expect(mocks.remove).toHaveBeenCalledWith("license", "B");
    expect(container.textContent).toContain("Devices1 of 2");
    expect(container.textContent).toContain("Device BRemoved");

    mocks.allowAgain.mockResolvedValueOnce({ count: 2, device: device("B") });
    await click("Allow again: Device B");
    expect(mocks.allowAgain).toHaveBeenCalledWith("license", "B");
    expect(container.textContent).toContain("Devices2 of 2");
  });

  it("keeps the list and says why when a device can't be allowed again", async () => {
    const container = renderDevices(list([device("A"), device("B"), device("C", true)]));
    mocks.allowAgain.mockRejectedValueOnce(new ResponseError("Every device is taken."));

    await click("Allow again: Device C");

    expect(mocks.showAlert).toHaveBeenCalledWith("Every device is taken.", "error");
    expect(container.textContent).toContain("Device CRemoved");
    expect(screen.getByRole<HTMLButtonElement>("button", { name: "Allow again: Device C" }).disabled).toBe(false);
  });

  it("explains an empty list", () => {
    expect(renderDevices(list([])).textContent).toContain(
      "Devices appear here when your app verifies the key with a device_id.",
    );
  });

  it("loads the next page below the devices already shown", async () => {
    const container = renderDevices(list([device("A"), device("B")], 2));
    const shownDevices = () => screen.getAllByRole("button", { name: /^(Remove|Allow again)/u });

    mocks.getPage.mockResolvedValueOnce({ ...list([device("B"), device("C", true)], 3), count: 5 });
    await click("Show more");
    expect(mocks.getPage).toHaveBeenCalledWith("license", 2);
    expect(shownDevices().map((button) => button.getAttribute("aria-label"))).toEqual([
      "Remove: Device A",
      "Remove: Device B",
      "Allow again: Device C",
    ]);
    expect(container.textContent).toContain("Devices5 of 2");

    mocks.getPage.mockRejectedValueOnce(new ResponseError());
    await click("Show more");
    expect(mocks.showAlert).toHaveBeenCalledWith("Something went wrong.", "error");
    expect(shownDevices()).toHaveLength(3);

    mocks.getPage.mockResolvedValueOnce(list([device("D")]));
    await click("Show more");
    expect(mocks.getPage).toHaveBeenLastCalledWith("license", 3);
    expect(shownDevices()).toHaveLength(4);
    expect(screen.queryByRole("button", { name: "Show more" })).toBeNull();
  });
});
