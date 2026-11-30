defmodule Heron.Jobs.ResumeOrphanedRuns do
  @moduledoc """
  Resumes runs left active with no Oban job advancing them, e.g. after a node shut down.

  A `:running` run with no active `Heron.Jobs.RunMigration` job gets a new one, which continues from
  the stored cursor. A `:pending` run with no active job gets `Heron.Jobs.FinalizeRun` if it never
  finalized, or `Heron.Jobs.RunMigration` if it did. Runs touched within the last ten minutes are
  left alone, since they are progressing or briefly between jobs, and so is a run a heartbeat or
  another job touches after it is found. A resumed run belongs to the new job, and a process left
  over from the old one stops; see "Ownership" in `Heron.Jobs.RunMigration`.

  A run whose job is still `executing` counts as alive, even if that job's node died. Oban's Lifeline
  plugin (or Oban Pro's DynamicLifeline) is what frees such a job, after which this job resumes the
  run.

  `Heron.Plugin` enqueues this job periodically.
  """

  use Oban.Worker, queue: :heron, max_attempts: 1

  alias Heron.Runner

  require Logger

  @stale_after_seconds 600

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    orphans =
      Heron.list_orphaned_running_runs(@stale_after_seconds) ++ Heron.list_orphaned_pending_runs(@stale_after_seconds)

    Enum.each(orphans, &recover/1)
  end

  defp recover(run) do
    case Runner.resolve_module(run) do
      {:ok, _module} ->
        case Heron.recover_run(run) do
          {:ok, _job} ->
            Logger.warning("Heron is resuming orphaned #{run.status} run #{run.id} of #{run.migration_name}")

          {:error, :no_longer_orphaned} ->
            :ok

          {:error, reason} ->
            Logger.error("Heron could not resume orphaned run #{run.id} of #{run.migration_name}: #{inspect(reason)}")
        end

      {:error, reason} ->
        Logger.warning(
          "Heron can't resume run #{run.id} of #{run.migration_name} on this node: #{reason}. A node with its " <>
            "code will resume it; if the migration was removed, stop the run."
        )
    end
  end
end
