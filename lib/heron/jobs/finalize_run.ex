defmodule Heron.Jobs.FinalizeRun do
  @moduledoc """
  Finishes starting a run created by `Heron.start/2`, `Heron.revert/2` or `Heron.resume/1`: runs
  `before_run/1` and the possibly slow count, writes `total_count`, and enqueues the first
  `Heron.Jobs.RunMigration`, handing the run to it.

  The job owns the run while it works; see "Ownership" in `Heron.Jobs.RunMigration`.
  """

  use Oban.Worker,
    queue: :heron,
    max_attempts: 1,
    unique: [period: :infinity, fields: [:worker, :args], keys: [:run_id], states: :incomplete]

  alias Heron.Finalize
  alias Heron.Ownership
  alias Heron.Run
  alias Heron.Runner

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{id: job_id, attempt: attempt, args: %{"run_id" => run_id}} = job) do
    with {:ok, run} <- claim(run_id, job_id, attempt),
         {:ok, module} <- Runner.resolve_module_for_job(run, job) do
      heartbeat = Heron.Heartbeat.start(fn -> Ownership.beat(run) end, Ownership.heartbeat_ms())

      prepared =
        try do
          Finalize.prepare_finalize(run, module)
        after
          Heron.Heartbeat.stop(heartbeat)
        end

      with {:ok, run, total_count} <- prepared do
        Finalize.commit_finalize(run, total_count, true)
      end
    end
  rescue
    exception ->
      Logger.warning("Heron could not finalize run #{run_id}: #{Exception.message(exception)}")
      fail_if_owned(run_id, job_id, attempt, {:start_failed, Exception.message(exception)})
      reraise exception, __STACKTRACE__
  catch
    kind, reason when kind in [:exit, :throw] ->
      Logger.warning("Heron could not finalize run #{run_id} (#{kind}): #{inspect(reason)}")
      fail_if_owned(run_id, job_id, attempt, {:start_failed, "#{kind}: #{inspect(reason)}"})
      :erlang.raise(kind, reason, __STACKTRACE__)
  end

  defp claim(run_id, job_id, attempt) do
    case Ownership.claim_run(run_id, job_id, attempt, finalize: true) do
      {:ok, run} -> {:ok, run}
      {:finalized, _run} -> {:cancel, "Run #{run_id} already finalized"}
      {:not_owner, run} -> {:cancel, "Run #{run_id} is now finalized by job #{run.oban_job_id}"}
      {:terminal, %Run{status: :stopped}} -> {:cancel, "Run #{run_id} stopped before finalize"}
      {:terminal, %Run{status: status}} -> {:cancel, "Run #{run_id} not :pending (got #{status})"}
      {:error, :not_found} -> {:cancel, "Run #{run_id} not found"}
      {:error, reason} -> {:cancel, "Could not claim run #{run_id}: #{inspect(reason)}"}
    end
  end

  defp fail_if_owned(run_id, job_id, attempt, reason) do
    Heron.mark_finalize_failed(%Run{id: run_id, oban_job_id: job_id, oban_job_attempt: attempt}, reason)
  end
end
