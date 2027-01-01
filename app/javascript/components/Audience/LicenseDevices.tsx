import * as React from "react";

import {
  allowLicenseDeviceAgain,
  getLicenseDevices,
  LicenseDevices as LicenseDevicesData,
  removeLicenseDevice,
} from "$app/data/customers";
import { assertResponseError } from "$app/utils/request";

import { Button } from "$app/components/Button";
import { showAlert } from "$app/components/server-components/Alert";
import { CardContent } from "$app/components/ui/Card";

export const LicenseDevices = ({
  licenseId,
  devices,
  onChange,
  formatDate,
}: {
  licenseId: string;
  devices: LicenseDevicesData;
  onChange: (change: (devices: LicenseDevicesData) => LicenseDevicesData) => void;
  formatDate: (date: Date) => string;
}) => {
  const [isLoading, setIsLoading] = React.useState(false);

  const withLoading = async (action: () => Promise<void>) => {
    setIsLoading(true);
    try {
      await action();
    } catch (e) {
      assertResponseError(e);
      showAlert(e.message, "error");
    } finally {
      setIsLoading(false);
    }
  };

  const handleUpdate = (update: typeof removeLicenseDevice, deviceId: string, message: string) =>
    withLoading(async () => {
      const { count, device } = await update(licenseId, deviceId);
      onChange((devices) => ({
        ...devices,
        count,
        items: devices.items.map((item) => (item.id === device.id ? device : item)),
      }));
      showAlert(message, "success");
    });

  const handleShowMore = (page: number) =>
    withLoading(async () => {
      const nextDevices = await getLicenseDevices(licenseId, page);
      onChange(({ items }) => {
        // A page can repeat devices, because one that was used in the meantime moves to the top.
        const newItems = nextDevices.items.filter(({ id }) => !items.some((item) => item.id === id));
        return { ...nextDevices, items: [...items, ...newItems] };
      });
    });

  const { next_page: nextPage } = devices;

  return (
    <>
      <CardContent>
        <h5 className="grow font-bold">Devices</h5>
        {`${devices.count} of ${devices.limit}`}
      </CardContent>
      {devices.items.length === 0 ? (
        <CardContent>
          <p className="text-muted">
            Devices appear here when your app verifies the key with a <code>device_id</code>.
          </p>
        </CardContent>
      ) : null}
      {devices.items.map((device) => (
        <CardContent key={device.id}>
          <div className="min-w-0 flex-1 break-words">
            <h5>{device.name}</h5>
            <small className="block text-muted">
              {device.removed ? "Removed" : `Last used ${formatDate(new Date(device.last_seen_at))}`}
            </small>
          </div>
          {device.removed ? (
            <Button
              outline
              disabled={isLoading}
              onClick={() => void handleUpdate(allowLicenseDeviceAgain, device.id, "Device allowed again")}
              aria-label={`Allow again: ${device.name}`}
            >
              Allow again
            </Button>
          ) : (
            <Button
              outline
              disabled={isLoading}
              onClick={() => void handleUpdate(removeLicenseDevice, device.id, "Device removed")}
              aria-label={`Remove: ${device.name}`}
            >
              Remove
            </Button>
          )}
        </CardContent>
      ))}
      {nextPage ? (
        <CardContent>
          <Button onClick={() => void handleShowMore(nextPage)} disabled={isLoading} className="grow basis-0">
            Show more
          </Button>
        </CardContent>
      ) : null}
    </>
  );
};
