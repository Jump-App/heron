defmodule Heron.Jobs.RunMigration do
  @moduledoc """
  Runs one batch of a migration run, then enqueues itself for the next.

  Each job processes a single batch, so Oban shows progress and a node shutting down loses at most
  the batch in flight. Stopping a run cancels these jobs, including the one executing; see
  "Idempotency" in `Heron.Migration` for what that interrupts.

  ## Ownership

  A run belongs to one execution of one job at a time: `Heron.Jobs.FinalizeRun` while the run
  starts, then each `Heron.Jobs.RunMigration` in turn, handed on in the same transaction that
  enqueues the next job. Recovery and Stop take the run away from its current job.

  While a job works, it keeps its run fresh every five seconds, so `Heron.Jobs.ResumeOrphanedRuns`
  leaves the run alone however long a batch or count takes. A job checks that it still owns the run
  before each callback, and writes to the run only while it does. Its heartbeat kills its process
  within five seconds of the run being stopped or taken over, even when the process has outlived its
  Oban job (for example after Oban's Lifeline rescued it), or when the job was run again by hand. A
  callback already running can overlap the next owner's work for up to those five seconds, so keep
  batches idempotent.

  Between batches, a job waits out the migration's `throttle_ms`: a throttle under a second while
  it still holds the run, a longer one by scheduling the next job that far ahead.
  """

  use Oban.Worker, queue: :heron, max_attempts: 1

  alias Heron.ErrorShape
  alias Heron.Events
  alias Heron.Ownership
  alias Heron.Run
  alias Heron.Runner

  @impl Oban.Worker
  def perform(%Oban.Job{id: job_id, attempt: attempt, args: %{"run_id" => run_id}} = job) do
    with {:ok, run} <- claim(run_id, job_id, attempt) do
      heartbeat = Heron.Heartbeat.start(fn -> Ownership.beat(run) end, Ownership.heartbeat_ms())

      result =
        try do
          work(run, job)
        after
          Heron.Heartbeat.stop(heartbeat)
        end

      # Handing the run to the next job happens after the heartbeat stops, so the heartbeat never
      # mistakes it for a takeover.
      case result do
        {:schedule, run, delay_seconds} -> schedule_next_batch(run, delay_seconds)
        other -> other
      end
    end
  rescue
    exception ->
      fail_if_owned(
        run_id,
        job_id,
        attempt,
        "Job crashed: #{Exception.message(exception)}",
        ErrorShape.build(exception)
      )

      reraise exception, __STACKTRACE__
  catch
    kind, reason when kind in [:exit, :throw] ->
      fail_if_owned(
        run_id,
        job_id,
        attempt,
        "Job crashed: #{kind}: #{inspect(reason)}",
        ErrorShape.build({kind, reason})
      )

      :erlang.raise(kind, reason, __STACKTRACE__)
  end

  defp work(run, job) do
    with {:ok, module} <- Runner.resolve_module_for_job(run, job),
         {:ok, run} <- handle_skip(module, run),
         %Run{} = run <- mark_running(run),
         {:ok, run} <- maybe_before_run(module, run) do
      execute_and_schedule(module, run)
    end
  end

  defp claim(run_id, job_id, attempt) do
    case Ownership.claim_run(run_id, job_id, attempt) do
      {:ok, run} -> {:ok, run}
      {:not_owner, run} -> cancel_terminal(run)
      {:terminal, run} -> cancel_terminal(run)
      {:error, :not_found} -> {:cancel, "Run #{run_id} not found"}
      {:error, reason} -> {:cancel, "Could not claim run #{run_id}: #{inspect(reason)}"}
    end
  end

  # The run as this job sees it, so the failure only lands while the job still owns the run.
  defp fail_if_owned(run_id, job_id, attempt, message, error) do
    case Heron.get_run(run_id) do
      %Run{status: status} = run when status in [:pending, :running] ->
        fail(%{run | oban_job_id: job_id, oban_job_attempt: attempt}, message, error)

      _ ->
        :ok
    end
  end

  defp cancel_terminal(%Run{status: status, id: id, oban_job_id: owner}) when status in [:pending, :running],
    do: {:cancel, "Run #{id} is now advanced by job #{owner}"}

  defp cancel_terminal(%Run{status: status}), do: {:cancel, "Migration is already #{status}"}

  defp fail(run, message, error) do
    case Runner.fail_run(run, message, Runner.default_on_log(), error) do
      {:ok, failed} -> Events.failed(failed, message)
      {:terminal, _run} -> :ok
    end

    {:cancel, message}
  end

  defp handle_skip(module, run) do
    case Runner.check_skip(module, run) do
      {:skipped, run} ->
        Events.completed(run)
        {:cancel, "Migration skipped"}

      {:terminal, terminal_run} ->
        cancel_terminal(terminal_run)

      :continue ->
        {:ok, run}

      {:error, reason} ->
        {:cancel, "Failed to skip migration: #{inspect(reason)}"}
    end
  end

  defp mark_running(run) do
    case Runner.mark_running(run) do
      {:ok, run} -> run
      {:terminal, terminal} -> cancel_terminal(terminal)
      {:error, :not_found} -> {:cancel, "Run #{run.id} not found"}
    end
  end

  defp maybe_before_run(module, run) do
    case Runner.maybe_before_run(module, run) do
      {:ok, run} ->
        {:ok, run}

      {:terminal, terminal_run} ->
        cancel_terminal(terminal_run)

      {:error, reason} ->
        fail(run, "before_run failed: #{inspect(reason)}", ErrorShape.build(reason, hook: :before_run))
    end
  end

  defp execute_and_schedule(module, run) do
    case Runner.execute_batch(module, run) do
      {:continue, run, _batch_ids} ->
        Events.batch(run)
        {:schedule, run, throttle(module.throttle_ms())}

      {:done, run} ->
        Events.completed(run)
        :ok

      {:terminal, terminal_run} ->
        cancel_terminal(terminal_run)

      {:error, run, message} ->
        Events.failed(run, message)
        {:cancel, message}
    end
  end

  # Oban schedules jobs to the second, so a throttle under a second is slept here, while the heartbeat
  # still runs. A longer one schedules the next job, which owns the run while it waits.
  defp throttle(throttle_ms) when throttle_ms < 1_000 do
    Process.sleep(throttle_ms)
    0
  end

  defp throttle(throttle_ms), do: div(throttle_ms + 999, 1_000)

  defp schedule_next_batch(run, delay_seconds) do
    opts = if delay_seconds > 0, do: [schedule_in: delay_seconds], else: []

    case Ownership.enqueue_next_batch(run, opts) do
      {:ok, _job} ->
        :ok

      {tag, current} when tag in [:not_owner, :terminal] ->
        cancel_terminal(current)

      {:error, reason} ->
        fail(run, "Failed to enqueue next batch: #{inspect(reason)}", ErrorShape.build(reason, hook: :enqueue_batch))
    end
  end
end
