defmodule Heron.Jobs.StartNext do
  @moduledoc """
  Starts the next eligible migration, one per tick, when no run is active.

  A migration is eligible when `skip?/0` is false, its start window (if any) is open, and it has no
  prior run: a migration that has ever run, even one later reverted, is left for manual control.
  A `:preview_failed` row is a dry-run artifact, not a run, so it does not count.
  The start itself enforces the remaining rules, such as dependencies being completed, and checks
  again that nothing is active and the migration has never run.

  `Heron.Plugin` enqueues this job periodically unless `auto_start: false`. Its uniqueness keeps at
  most one of these jobs incomplete at a time, and each start checks that no run is active and
  inserts its run under one database lock, so a job that outlived its execution can't start a
  second migration alongside another one.
  """

  use Oban.Worker,
    queue: :heron,
    max_attempts: 1,
    unique: [period: :infinity, fields: [:worker], states: :incomplete]

  alias Heron.Registry
  alias Heron.Starts
  alias Heron.StartWindow
  alias Heron.Util

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    start_one(Registry.list())
    :ok
  end

  @doc """
  Starts the first eligible migration in `migrations`, unless one is already active. Returns
  `:started` if it started one, `:none` otherwise.
  """
  @spec start_one([{module(), String.t()}], DateTime.t()) :: :started | :none
  def start_one(migrations, now \\ DateTime.utc_now()) do
    if Heron.any_active?() do
      :none
    else
      if Enum.find(migrations, fn {module, _ts} -> try_start(module, now) end), do: :started, else: :none
    end
  end

  defp try_start(module, now) do
    safe_eligible?(module, now) and start(module) == :started
  end

  defp safe_eligible?(module, now) do
    eligible?(module, now)
  rescue
    error ->
      Logger.warning("Heron couldn't check whether to start #{Util.short_name(module)}: #{Exception.message(error)}")
      false
  catch
    kind, reason when kind in [:exit, :throw] ->
      Logger.warning("Heron couldn't check whether to start #{Util.short_name(module)}: #{kind}: #{inspect(reason)}")
      false
  end

  defp eligible?(module, now) do
    not Util.callback?(module, :skip?) and
      StartWindow.open?(start_window(module), now) and
      is_nil(Heron.latest_run_for_timestamp(module.__migration_timestamp__()))
  end

  defp start_window(module) do
    if Util.exported?(module, :start_window, 0), do: module.start_window()
  end

  defp start(module) do
    case safe_begin(module) do
      {:ok, run} ->
        finalize(module, run)
        :started

      {:error, reason} ->
        Logger.info("Heron skipped auto-starting #{Util.short_name(module)}: #{inspect(reason)}")
        :skipped
    end
  end

  defp finalize(module, run) do
    case Heron.enqueue_finalize(run) do
      {:ok, _job} ->
        Logger.info("Heron auto-started #{Util.short_name(module)}")

      {:error, reason} ->
        Heron.mark_finalize_failed(run, {:enqueue_failed, reason})
        Logger.warning("Heron could not enqueue finalize for #{Util.short_name(module)}: #{inspect(reason)}")
    end
  end

  defp safe_begin(module) do
    Starts.begin_when_idle(module)
  rescue
    error ->
      Logger.warning("Heron.begin_migration raised for #{Util.short_name(module)}: #{Exception.message(error)}")
      {:error, {:start_failed, Exception.message(error)}}
  catch
    kind, reason when kind in [:exit, :throw] ->
      Logger.warning("Heron.begin_migration #{kind} for #{Util.short_name(module)}: #{inspect(reason)}")
      {:error, {:start_failed, "#{kind}: #{inspect(reason)}"}}
  end
end
