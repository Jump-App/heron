defmodule Heron.Finalize do
  @moduledoc false

  alias Ecto.Multi
  alias Heron.Config
  alias Heron.ErrorShape
  alias Heron.Events
  alias Heron.Jobs
  alias Heron.Messages
  alias Heron.Ownership
  alias Heron.Run
  alias Heron.Runs
  alias Heron.Util

  require Logger

  @doc """
  Enqueues `Heron.Jobs.FinalizeRun` for a `:pending` run created by `begin_migration/2`, and hands
  the run to that job. The job finishes the start independently of the caller, so a disconnected UI
  does not orphan the run.
  """
  @spec enqueue_finalize(Run.t()) :: {:ok, Oban.Job.t()} | {:error, term()}
  def enqueue_finalize(%Run{id: id}) do
    Multi.new()
    |> Multi.run(:run, fn _repo, _changes ->
      case Runs.lock_run(id) do
        %Run{status: :pending, finalized_at: nil} = current -> {:ok, current}
        %Run{status: :pending} -> {:error, :already_finalized}
        %Run{status: status} -> {:error, {:not_pending, status}}
        nil -> {:error, :not_found}
      end
    end)
    |> Ownership.insert_job(:job, Jobs.new(:finalize_run, %{run_id: id}))
    |> Ownership.hand_over(fn %{job: job} -> job end)
    |> repo().transaction()
    |> case do
      {:ok, %{job: job}} -> {:ok, job}
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end

  @doc """
  Completes a started migration: runs the (potentially slow) `total_count`
  query, updates the run with the count, and enqueues `Jobs.RunMigration` to
  execute the migration in batches.

  Re-checks the run's status before writing `total_count` and enqueueing so a
  concurrent Stop is honored. On any failure, flips the run to `:failed` via
  `mark_finalize_failed/2` and returns `{:error, reason}`.

  With `enqueue: false` the run is finalized without enqueuing its first batch, for running it in
  the current process (see `run_now/2`).

  Called by `Heron.Jobs.FinalizeRun`, `start_migration/2` and `run_now/2`.
  """
  def finalize_run(%Run{} = run, module, opts \\ []) do
    with {:ok, run, total_count} <- prepare_finalize(run, module) do
      commit_finalize(run, total_count, Keyword.get(opts, :enqueue, true))
    end
  end

  @spec prepare_finalize(Run.t(), module()) ::
          {:ok, Run.t(), non_neg_integer() | nil} | {:cancel, atom()} | {:error, term()}
  def prepare_finalize(%Run{} = run, module) do
    with {:ok, run} <- initialize(module, run) do
      case compute_total_count(module, run) do
        {:ok, total_count} ->
          {:ok, run, total_count}

        {:error, reason} ->
          mark_finalize_failed(run, reason)
          {:error, reason}
      end
    end
  end

  defp initialize(module, run) do
    case Heron.Runner.maybe_before_run(module, run) do
      {:ok, run} ->
        {:ok, run}

      {:terminal, %Run{status: :stopped}} ->
        {:cancel, :stopped}

      {:terminal, %Run{status: :pending, finalized_at: nil}} ->
        {:cancel, :not_owner}

      {:terminal, %Run{status: :pending}} ->
        {:cancel, :already_finalized}

      {:terminal, %Run{status: status}} ->
        {:error, {:not_pending, status}}

      {:error, reason} ->
        mark_finalize_failed(run, {:before_run_failed, reason})
        {:error, {:before_run_failed, reason}}
    end
  end

  @spec commit_finalize(Run.t(), non_neg_integer() | nil, boolean()) ::
          {:ok, Run.t()} | {:cancel, atom()} | {:error, term()}
  def commit_finalize(run, total_count, enqueue?) do
    case claim_finalize(run, total_count, enqueue?) do
      {:ok, %{owner: owned}} ->
        {:ok, owned}

      {:ok, %{claim: updated}} ->
        {:ok, updated}

      {:error, :claim, {:not_pending, :stopped}, _changes} ->
        {:cancel, :stopped}

      {:error, :claim, {:not_pending, status}, _changes} ->
        {:error, {:not_pending, status}}

      {:error, :claim, :already_finalized, _changes} ->
        {:cancel, :already_finalized}

      {:error, :claim, :not_owner, _changes} ->
        {:cancel, :not_owner}

      {:error, :claim, :not_found, _changes} ->
        {:error, :not_found}

      {:error, :run_job, reason, _changes} ->
        Logger.warning("Heron could not enqueue the first batch for run #{run.id}: #{inspect(reason)}")
        mark_finalize_failed(run, {:enqueue_failed, reason})
        {:error, {:enqueue_failed, reason}}
    end
  end

  defp claim_finalize(%Run{id: run_id, oban_job_id: owner, oban_job_attempt: attempt} = run, total_count, enqueue?) do
    Multi.new()
    |> Multi.run(:claim, fn _repo, _changes ->
      case Runs.lock_run(run_id) do
        %Run{status: :pending, finalized_at: nil, oban_job_id: ^owner, oban_job_attempt: ^attempt} = current ->
          current
          |> Run.changeset(%{
            total_count: total_count,
            records_baseline: run.records_processed,
            finalized_at: DateTime.utc_now()
          })
          |> repo().update()

        %Run{status: :pending, finalized_at: nil} ->
          {:error, :not_owner}

        %Run{status: :pending} ->
          {:error, :already_finalized}

        %Run{status: status} ->
          {:error, {:not_pending, status}}

        nil ->
          {:error, :not_found}
      end
    end)
    |> maybe_enqueue_run_job(enqueue?)
    |> repo().transaction()
  end

  defp maybe_enqueue_run_job(multi, false), do: multi

  defp maybe_enqueue_run_job(multi, true) do
    multi
    |> Ownership.insert_job(:run_job, fn %{claim: claim} -> Ownership.run_job(claim) end)
    |> Multi.run(:owner, fn _repo, %{claim: claim, run_job: job} ->
      claim |> Run.changeset(%{oban_job_id: job.id, oban_job_attempt: nil}) |> repo().update()
    end)
  end

  @doc """
  Atomically flips an unfinalized `:pending` run to `:failed` with a friendly message and
  broadcasts `:migration_failed`, as long as `run`'s owner (its `oban_job_id`) still owns it.
  No-op on any non-`:pending` status, on a run whose `finalized_at` is already set, and on a run
  since handed to another job — a row stopped by a concurrent `stop_run/1`, claimed by a finalizer
  that already enqueued its worker, or being finalized by a replacement finalizer is left alone.
  """
  @spec mark_finalize_failed(Run.t(), term()) :: :ok
  def mark_finalize_failed(%Run{id: run_id, oban_job_id: owner, oban_job_attempt: attempt}, reason) do
    message = Messages.friendly_count_error_message(reason)

    repo().transact(fn ->
      case Runs.lock_run(run_id) do
        %Run{status: :pending, finalized_at: nil, oban_job_id: ^owner, oban_job_attempt: ^attempt} = current ->
          current
          |> Run.changeset(%{
            status: :failed,
            error_message: message,
            error: ErrorShape.build(reason, hook: :finalize),
            completed_at: DateTime.utc_now()
          })
          |> repo().update()

        _ ->
          {:error, :not_pending}
      end
    end)
    |> case do
      {:ok, failed} -> Events.failed(failed, message)
      {:error, _} -> :ok
    end

    :ok
  end

  @spec recount(module(), Run.t()) :: {:ok, non_neg_integer() | nil} | {:error, term()}
  def recount(module, run), do: compute_total_count(module, run)

  defp compute_total_count(module, run) do
    cond do
      not module.pre_start_count?() -> {:ok, nil}
      module.strategy() == :backfill -> backfill_total_count(module, run)
      true -> non_backfill_total_count(module, run.direction)
    end
  end

  defp non_backfill_total_count(module, direction) do
    count_callback = if direction == :reverse, do: :reverse_total_count, else: :total_count

    if Util.exported?(module, count_callback, 0) do
      {:ok, apply(module, count_callback, [])}
    else
      {:ok, nil}
    end
  rescue
    exception ->
      Logger.warning("Pre-start total_count/0 raised for #{inspect(module)}: #{Exception.message(exception)}")

      {:error, {:start_failed, Exception.message(exception)}}
  catch
    kind, reason when kind in [:exit, :throw] ->
      Logger.warning("Pre-start total_count/0 #{kind} for #{inspect(module)}: #{inspect(reason)}")

      {:error, {:start_failed, "#{kind}: #{inspect(reason)}"}}
  end

  defp backfill_total_count(module, run) do
    query_timeout_ms = module.query_timeout_ms()
    count = repo().aggregate(Runs.direction_query(module, run), :count, timeout: query_timeout_ms)
    {:ok, count}
  rescue
    error in [Postgrex.Error, DBConnection.ConnectionError] ->
      Logger.warning("Pre-start count failed for #{inspect(module)}: #{Exception.message(error)}")

      {:error, count_error_tag(error)}

    error ->
      Logger.warning("Pre-start count raised for #{inspect(module)}: #{Exception.message(error)}")

      {:error, {:start_failed, Exception.message(error)}}
  catch
    :exit, {:timeout, _} = reason ->
      Logger.warning("Pre-start count exit (timeout) for #{inspect(module)}: #{inspect(reason)}")

      {:error, :count_timeout}

    kind, reason when kind in [:exit, :throw] ->
      Logger.warning("Pre-start count #{kind} for #{inspect(module)}: #{inspect(reason)}")

      {:error, {:start_failed, "#{kind}: #{inspect(reason)}"}}
  end

  defp count_error_tag(error) do
    case Messages.classify_db_error(error) do
      :timeout -> :count_timeout
      :query_failed -> {:count_failed, Exception.message(error)}
      :unavailable -> :count_unavailable
    end
  end

  defp repo, do: Config.repo()
end
