import { CheckCircle, ChevronDown, ChevronUp, Circle, Lock, X } from "@boxicons/react";
import * as React from "react";

import { classNames } from "$app/utils/classNames";

import { Button, NavigationButton } from "$app/components/Button";
import { Modal } from "$app/components/Modal";
import { Pill } from "$app/components/ui/Pill";
import { Row, RowActions, RowContent, Rows } from "$app/components/ui/Rows";
import { useRunOnce } from "$app/components/useRunOnce";

export type SetupGuideStep = {
  key: string;
  title: string;
  description: string;
  link: string;
  cta: string;
  done: boolean;
  locked: boolean;
  optional: boolean;
};

const EXPANDED_KEY = "dashboardSetupGuideExpanded";

const plainButton =
  "all-unset -my-2 min-h-11 cursor-pointer items-center rounded focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-current focus-visible:outline-solid";

const StepRow = ({ step, next }: { step: SetupGuideStep; next: boolean }) => {
  const StatusIcon = step.done ? CheckCircle : step.locked ? Lock : Circle;
  return (
    <Row role="listitem" className={classNames("items-start", step.done && "py-3")}>
      <RowContent className="items-start gap-3">
        <StatusIcon
          {...(step.done ? { pack: "filled" as const } : {})}
          aria-hidden="true"
          className={classNames("mt-0.5 size-5 shrink-0", step.done ? "text-green" : "text-foreground/70")}
        />
        <div className="grid gap-1">
          <div className="flex flex-wrap items-center gap-2">
            {step.done ? (
              <span>
                {step.title}
                <span className="sr-only"> (done)</span>
              </span>
            ) : (
              <strong>
                {step.title}
                {step.locked ? <span className="sr-only"> (locked)</span> : null}
              </strong>
            )}
            {step.optional ? <Pill size="small">Optional</Pill> : null}
          </div>
          {step.done ? null : <p className="text-foreground/70">{step.description}</p>}
        </div>
      </RowContent>
      {step.done || step.locked ? null : (
        // Only the next step gets a button, so the page has one thing asking to be pressed.
        <RowActions className="self-center max-sm:justify-start">
          {next ? (
            <NavigationButton href={step.link} color="accent" className="whitespace-nowrap max-sm:w-full">
              {step.cta}
            </NavigationButton>
          ) : (
            <a href={step.link} className="-my-2 flex min-h-11 items-center whitespace-nowrap max-sm:ml-8">
              {step.cta}
            </a>
          )}
        </RowActions>
      )}
    </Row>
  );
};

export const SetupGuide = ({ steps, onDismiss }: { steps: SetupGuideStep[]; onDismiss: () => void }) => {
  const uid = React.useId();
  const [expanded, setExpanded] = React.useState(false);
  const [confirmingDismiss, setConfirmingDismiss] = React.useState(false);
  const required = steps.filter((step) => !step.optional);
  // A locked step is the one shown only when nothing else is left, so its reason is in view.
  const next = required.find((step) => !step.done && !step.locked) ?? required.find((step) => !step.done);

  useRunOnce(() => {
    try {
      setExpanded(window.localStorage.getItem(EXPANDED_KEY) === "true");
    } catch {
      // Keep the default if the browser blocks preference storage.
    }
  });

  if (!next) return null;

  const toggle = () => {
    setExpanded(!expanded);
    try {
      window.localStorage.setItem(EXPANDED_KEY, JSON.stringify(!expanded));
    } catch {
      // The list still toggles for the current visit.
    }
  };

  return (
    <section aria-labelledby={`${uid}-title`} className="grid gap-4">
      <div className="flex flex-wrap items-center justify-between gap-x-4">
        <h2 id={`${uid}-title`}>Getting started</h2>
        <div className="flex items-center gap-1">
          <button
            type="button"
            aria-expanded={expanded}
            aria-controls={`${uid}-steps`}
            onClick={toggle}
            className={classNames(plainButton, "flex gap-2")}
          >
            <span aria-hidden="true" className="flex gap-1 max-sm:hidden">
              {required.map((step) => (
                <span
                  key={step.key}
                  className={classNames("h-1.5 w-4 rounded-full", step.done ? "bg-foreground" : "bg-foreground/20")}
                />
              ))}
            </span>
            <span className="underline">
              {required.filter((step) => step.done).length} of {required.length} done
              <span className="max-sm:sr-only"> · All steps</span>
            </span>
            {expanded ? <ChevronUp className="size-5" /> : <ChevronDown className="size-5" />}
          </button>
          <button
            type="button"
            aria-label="Dismiss getting started"
            onClick={() => setConfirmingDismiss(true)}
            className={classNames(plainButton, "-mr-3 grid w-11 place-items-center")}
          >
            <X className="size-5" />
          </button>
        </div>
      </div>
      <Rows id={`${uid}-steps`} role="list">
        {(expanded ? steps : [next]).map((step) => (
          <StepRow key={step.key} step={step} next={step === next} />
        ))}
      </Rows>
      <Modal
        open={confirmingDismiss}
        onClose={() => setConfirmingDismiss(false)}
        title="Hide getting started checklist?"
        footer={
          <>
            <Button onClick={() => setConfirmingDismiss(false)}>Cancel</Button>
            <Button
              color="danger"
              onClick={() => {
                setConfirmingDismiss(false);
                onDismiss();
              }}
            >
              Yes, hide it
            </Button>
          </>
        }
      >
        <p>The checklist will be permanently hidden and cannot be brought back.</p>
      </Modal>
    </section>
  );
};
