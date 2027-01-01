import { Plus, Trash } from "@boxicons/react";
import * as React from "react";

import { Button } from "$app/components/Button";
import type { WeeklyAvailabilityRule } from "$app/components/ProductEdit/state";
import { Input } from "$app/components/ui/Input";
import { Select } from "$app/components/ui/Select";

const weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];

export const WeeklyAvailabilityEditor = ({
  rules,
  closedDates,
  onRulesChange,
  onClosedDatesChange,
}: {
  rules: WeeklyAvailabilityRule[];
  closedDates: string[];
  onRulesChange: (rules: WeeklyAvailabilityRule[]) => void;
  onClosedDatesChange: (dates: string[]) => void;
}) => {
  const [dateToClose, setDateToClose] = React.useState("");
  const updateRule = (index: number, update: Partial<WeeklyAvailabilityRule>) =>
    onRulesChange(rules.map((rule, currentIndex) => (index === currentIndex ? { ...rule, ...update } : rule)));

  return (
    <section className="grid gap-4" aria-label="Weekly hours">
      <div>
        <h3>Weekly hours</h3>
        <p className="text-muted">
          These hours repeat for eight weeks in your store's time zone. To end at midnight, set the end time to 12:00
          AM. Specific dates below still apply, even on days off.
        </p>
      </div>
      {rules.map((rule, index) => (
        <div className="grid gap-2 sm:grid-cols-[1fr_1fr_1fr_auto]" key={index}>
          <Select
            aria-label={`Weekday ${index + 1}`}
            value={rule.day_of_week}
            onChange={(event) => updateRule(index, { day_of_week: Number(event.target.value) })}
          >
            {weekdays.map((day, value) => (
              <option key={day} value={value}>
                {day}
              </option>
            ))}
          </Select>
          <Input
            type="time"
            aria-label={`Weekly from ${index + 1}`}
            value={rule.start_time}
            onChange={(event) => updateRule(index, { start_time: event.target.value })}
          />
          <Input
            type="time"
            aria-label={`Weekly to ${index + 1}`}
            value={rule.end_time}
            onChange={(event) => updateRule(index, { end_time: event.target.value })}
          />
          <Button
            aria-label={`Remove weekly hours ${index + 1}`}
            onClick={() => onRulesChange(rules.filter((_, currentIndex) => currentIndex !== index))}
          >
            <Trash className="size-5" />
          </Button>
        </div>
      ))}
      <div>
        <Button
          color="primary"
          onClick={() => onRulesChange([...rules, { day_of_week: 1, start_time: "09:00", end_time: "17:00" }])}
        >
          <Plus className="size-5" />
          Add weekly hours
        </Button>
      </div>
      <div className="grid gap-3 border-t border-border pt-4 mobile-app:gap-4">
        <h3>Days off</h3>
        <p className="text-muted">Skip repeating hours on a specific date. Specific-date hours still apply.</p>
        <div className="flex flex-wrap items-center gap-2">
          <Input
            type="date"
            aria-label="Closed date"
            value={dateToClose}
            onChange={(event) => setDateToClose(event.target.value)}
          />
          <Button
            disabled={!dateToClose || closedDates.includes(dateToClose)}
            onClick={() => {
              onClosedDatesChange([...closedDates, dateToClose].sort());
              setDateToClose("");
            }}
          >
            Add closed date
          </Button>
        </div>
        {closedDates.map((date) => (
          <div className="flex items-center gap-2" key={date}>
            <span>{date}</span>
            <Button
              aria-label={`Remove closed date ${date}`}
              onClick={() => onClosedDatesChange(closedDates.filter((item) => item !== date))}
            >
              <Trash className="size-5" />
            </Button>
          </div>
        ))}
      </div>
    </section>
  );
};
