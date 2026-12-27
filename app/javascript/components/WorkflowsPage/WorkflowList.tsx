import { Pencil, Trash } from "@boxicons/react";
import { Link, router } from "@inertiajs/react";
import * as React from "react";

import { Workflow } from "$app/types/workflow";
import { formatStatNumber } from "$app/utils/formatStatNumber";

import { Button } from "$app/components/Button";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { Modal } from "$app/components/Modal";
import { Search } from "$app/components/Search";
import { showAlert } from "$app/components/server-components/Alert";
import { InHeaderNav } from "$app/components/ui/PageHeader";
import { Placeholder, PlaceholderImage } from "$app/components/ui/Placeholder";
import { Table, TableBody, TableCaption, TableCell, TableHead, TableHeader, TableRow } from "$app/components/ui/Table";
import { Layout } from "$app/components/WorkflowsPage";

import placeholder from "$assets/images/placeholders/workflows.png";

type WorkflowListProps = {
  workflows: Workflow[];
};

const WorkflowList = ({ workflows }: WorkflowListProps) => {
  const loggedInUser = useLoggedInUser();
  const canManageWorkflow = !!loggedInUser?.policies.workflow.create;
  const newWorkflowButton = (
    <Button asChild color="accent">
      <Link
        href={Routes.new_workflow_path()}
        inert={!canManageWorkflow || undefined}
        className={!canManageWorkflow ? "opacity-30" : undefined}
      >
        New workflow
      </Link>
    </Button>
  );
  const [deletingWorkflow, setDeletingWorkflow] = React.useState<{
    id: string;
    name: string;
    state: "delete-confirmation" | "deleting";
  } | null>(null);
  const [query, setQuery] = React.useState("");
  const trimmedQuery = query.trim();
  const matchingWorkflows = trimmedQuery
    ? workflows.filter((workflow) => workflow.name.toLowerCase().includes(trimmedQuery.toLowerCase()))
    : workflows;
  const headerActions =
    workflows.length > 0 ? (
      <>
        <Search value={query} onSearch={setQuery} placeholder="Search workflows" />
        <InHeaderNav>{newWorkflowButton}</InHeaderNav>
      </>
    ) : (
      newWorkflowButton
    );

  return (
    <Layout title="Workflows" actions={headerActions} empty={workflows.length === 0}>
      {workflows.length > 0 ? (
        <div className="space-y-8 p-4 md:p-8">
          {matchingWorkflows.length > 0 ? (
            matchingWorkflows.map((workflow) => (
              <WorkflowRow
                key={workflow.external_id}
                workflow={workflow}
                canManageWorkflow={!!canManageWorkflow}
                onDelete={() =>
                  setDeletingWorkflow({ id: workflow.external_id, name: workflow.name, state: "delete-confirmation" })
                }
              />
            ))
          ) : (
            <Placeholder>
              <h4>No workflows found for &quot;{trimmedQuery}&quot;</h4>
            </Placeholder>
          )}
          {deletingWorkflow ? (
            <Modal
              open
              allowClose={deletingWorkflow.state === "delete-confirmation"}
              onClose={() => setDeletingWorkflow(null)}
              title="Delete workflow?"
              footer={
                <>
                  <Button disabled={deletingWorkflow.state === "deleting"} onClick={() => setDeletingWorkflow(null)}>
                    Cancel
                  </Button>
                  {deletingWorkflow.state === "deleting" ? (
                    <Button color="danger" disabled>
                      Deleting...
                    </Button>
                  ) : (
                    <Button
                      color="danger"
                      onClick={() => {
                        setDeletingWorkflow({ ...deletingWorkflow, state: "deleting" });
                        router.delete(Routes.workflow_path(deletingWorkflow.id), {
                          only: ["workflows", "flash"],
                          onSuccess: () => {
                            setDeletingWorkflow(null);
                          },
                          onError: () => {
                            setDeletingWorkflow((previous) =>
                              previous ? { ...previous, state: "delete-confirmation" } : previous,
                            );
                            showAlert("Sorry, something went wrong. Please try again.", "error");
                          },
                        });
                      }}
                    >
                      Delete
                    </Button>
                  )}
                </>
              }
            >
              <h4>
                Are you sure you want to delete the workflow "{deletingWorkflow.name}"? This action cannot be undone.
              </h4>
            </Modal>
          ) : null}
        </div>
      ) : (
        <div className="p-4 md:p-8">
          <Placeholder>
            <PlaceholderImage src={placeholder} />
            <h2>Automate emails with ease.</h2>
            <h4>Workflows allow you to send scheduled emails to a subset of your audience based on a trigger.</h4>
            {newWorkflowButton}
            <a href="/help/article/131-using-workflows-to-send-automated-updates" target="_blank" rel="noreferrer">
              Learn more about workflows
            </a>
          </Placeholder>
        </div>
      )}
    </Layout>
  );
};

const WorkflowRow = ({
  workflow,
  canManageWorkflow,
  onDelete,
}: {
  workflow: Workflow;
  canManageWorkflow: boolean;
  onDelete: () => void;
}) => {
  const header = (
    <div className="flex items-center max-sm:flex-wrap max-sm:gap-x-4 max-sm:gap-y-2">
      <h3 className="max-sm:grow max-sm:basis-24" style={{ marginRight: "auto" }}>
        {workflow.name}
      </h3>
      <div
        className="max-sm:ml-auto max-sm:shrink-0"
        style={{ display: "flex", gap: "var(--spacer-4)", alignItems: "center" }}
      >
        {workflow.published ? <small className="block">Published</small> : <small className="block">Unpublished</small>}
        <div className="flex flex-wrap gap-2">
          <Button asChild size="icon">
            <Link
              href={Routes.edit_workflow_path(workflow.external_id)}
              aria-label="Edit workflow"
              inert={!canManageWorkflow || undefined}
              className={!canManageWorkflow ? "opacity-30" : undefined}
            >
              <Pencil className="size-5" />
            </Link>
          </Button>
          <Button
            size="icon"
            color="danger"
            outline
            aria-label="Delete workflow"
            disabled={!canManageWorkflow}
            onClick={onDelete}
          >
            <Trash className="size-5" />
          </Button>
        </div>
      </div>
    </div>
  );

  return workflow.installments.length > 0 ? (
    <Table key={workflow.external_id}>
      <TableCaption>{header}</TableCaption>
      <TableHeader>
        <TableRow>
          <TableHead style={workflow.published ? { width: "40%" } : undefined}>Email</TableHead>
          {workflow.published ? (
            <>
              <TableHead>Delay</TableHead>
              <TableHead>Sent</TableHead>
              <TableHead>Opens</TableHead>
              <TableHead>Clicks</TableHead>
            </>
          ) : null}
        </TableRow>
      </TableHeader>
      <TableBody>
        {workflow.installments.map((installment) => (
          <TableRow key={installment.external_id}>
            <TableCell>{installment.name}</TableCell>
            {workflow.published ? (
              <>
                <TableCell label="Delay">
                  {installment.delayed_delivery_time_duration} {installment.displayed_delayed_delivery_time_period}
                </TableCell>
                <TableCell label="Sent" className="whitespace-nowrap">
                  {formatStatNumber({ value: installment.sent_count ?? 0 })}
                </TableCell>
                <TableCell label="Opens" className="whitespace-nowrap">
                  {`${formatStatNumber({ value: installment.open_rate ?? 0 })}%`}
                </TableCell>
                <TableCell label="Clicks" className="whitespace-nowrap">
                  {formatStatNumber({ value: installment.click_count })}
                </TableCell>
              </>
            ) : null}
          </TableRow>
        ))}
      </TableBody>
    </Table>
  ) : (
    <section className="flex flex-col gap-4" key={workflow.external_id}>
      {header}
      <Placeholder>
        <h4>
          No emails yet,{" "}
          <Link
            href={Routes.workflow_emails_path(workflow.external_id)}
            inert={!canManageWorkflow || undefined}
            className={!canManageWorkflow ? "opacity-30" : undefined}
          >
            add one
          </Link>
        </h4>
      </Placeholder>
    </section>
  );
};

export default WorkflowList;
