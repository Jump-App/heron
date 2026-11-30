defmodule Heron.Recovery do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Multi
  alias Heron.Config
  alias Heron.Jobs
  alias Heron.Ownership
  alias Heron.Run
  alias Heron.Runs

  @active_oban_states Oban.Job.unique_states(:incomplete) |> Enum.map(&Atom.to_string/1)

  @doc """
  Lists `:running` runs with no active run job and untouched for at least
  `stale_after_seconds`. The staleness window excludes runs progressing normally
  (`updated_at` bumps every batch) or briefly between jobs.
  """
  @spec list_orphaned_running_runs(non_neg_integer()) :: [Run.t()]
  def list_orphaned_running_runs(stale_after_seconds) do
    stale_runs_without_jobs(:running, stale_after_seconds, [:run_migration])
  end

  @doc """
  Lists `:pending` runs with no active `FinalizeRun` or `RunMigration` job
  and untouched for at least `stale_after_seconds`. The caller re-enqueues
  `FinalizeRun` when `finalized_at` is nil, otherwise `RunMigration`.
  """
  @spec list_orphaned_pending_runs(non_neg_integer()) :: [Run.t()]
  def list_orphaned_pending_runs(stale_after_seconds) do
    stale_runs_without_jobs(:pending, stale_after_seconds, [:finalize_run, :run_migration])
  end

  defp stale_runs_without_jobs(status, stale_after_seconds, worker_keys) do
    cutoff = DateTime.add(DateTime.utc_now(), -stale_after_seconds, :second)
    with_jobs = run_ids_with_active_jobs(worker_keys)

    from(r in Run,
      where: r.status == ^status and r.updated_at < ^cutoff,
      where: r.id not in ^with_jobs
    )
    |> repo().all()
  end

  # Reads through Oban's own configuration, so its prefix (and repo) apply.
  defp run_ids_with_active_jobs(worker_keys) do
    workers = Enum.map(worker_keys, &Jobs.worker_name/1)
    active_states = @active_oban_states

    query =
      from(j in Oban.Job,
        where: j.worker in ^workers and j.state in ^active_states,
        select: fragment("?->>'run_id'", j.args)
      )

    Config.oban()
    |> Oban.config()
    |> Oban.Repo.all(query)
    |> Enum.flat_map(fn run_id ->
      case Ecto.Type.cast(:id, run_id) do
        {:ok, id} -> [id]
        :error -> []
      end
    end)
  end

  @doc """
  Recovers a run found by `list_orphaned_running_runs/1` or `list_orphaned_pending_runs/1`: enqueues
  `Heron.Jobs.FinalizeRun` for a `:pending` run that never finalized, otherwise `Heron.Jobs.RunMigration`,
  and gives the run to the new job.

  `observed` must be the run as it was listed. If its status, owner, `updated_at` or `finalized_at` has
  changed since, a heartbeat or another job has touched it, so it is left alone and
  `{:error, :no_longer_orphaned}` is returned.

  The `:cursor` strategy resumes from the persisted cursor (`id > cursor`); the `:backfill` strategy
  relies on the migration's `query/1` excluding already-processed records. A batch in flight when the
  node shut down may be re-run, so `migrate_batch/2` must tolerate reprocessing. A worker still running
  from before no longer owns the run, so it can't advance it any further.
  """
  @spec recover_run(Run.t()) :: {:ok, Oban.Job.t()} | {:error, term()}
  def recover_run(%Run{id: id} = observed) do
    Multi.new()
    |> Multi.run(:run, fn _repo, _changes ->
      case Runs.lock_run(id) do
        nil -> {:error, :not_found}
        current -> if unchanged?(current, observed), do: {:ok, current}, else: {:error, :no_longer_orphaned}
      end
    end)
    |> Ownership.insert_job(:job, fn %{run: run} -> recovery_job(run) end)
    |> Ownership.hand_over(fn %{job: job} -> job end)
    |> repo().transaction()
    |> case do
      {:ok, %{job: job}} -> {:ok, job}
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end

  defp unchanged?(%Run{} = current, %Run{} = observed) do
    current.status in [:pending, :running] and current.status == observed.status and
      Ownership.same_owner?(current, observed) and same_time?(current.updated_at, observed.updated_at) and
      same_time?(current.finalized_at, observed.finalized_at)
  end

  defp same_time?(nil, nil), do: true
  defp same_time?(%DateTime{} = a, %DateTime{} = b), do: DateTime.compare(a, b) == :eq
  defp same_time?(_a, _b), do: false

  defp recovery_job(%Run{status: :pending, finalized_at: nil, id: id}), do: Jobs.new(:finalize_run, %{run_id: id})
  defp recovery_job(%Run{id: id}), do: Jobs.new(:run_migration, %{run_id: id}, unique: Jobs.run_unique())

  defp repo, do: Config.repo()
end
