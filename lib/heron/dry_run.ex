defmodule Heron.DryRun do
  @moduledoc false

  import Ecto.Query

  alias Heron.Config
  alias Heron.ErrorShape
  alias Heron.Messages
  alias Heron.Migration
  alias Heron.Run
  alias Heron.Runs
  alias Heron.Starts
  alias Heron.Util

  require Logger

  @default_dry_run_sample_size 100
  @dry_run_timeout_message "Database query timed out. Consider increasing query_timeout_ms or reducing batch_size for this migration."

  @spec dry_run(module(), keyword()) ::
          {:ok,
           %{
             total_count: integer() | nil,
             sample: list(),
             sample_count: non_neg_integer()
           }}
          | {:error,
             :skipped
             | :timeout
             | :unavailable
             | {:query_failed, String.t()}
             | {:invalid_setting, atom(), term()}
             | {:invalid_metadata, String.t()}}
  def dry_run(module, opts \\ []) do
    if Util.exported?(module, :skip?, 0) and module.skip?() do
      {:error, :skipped}
    else
      with :ok <- Migration.validate_settings(module),
           {:ok, metadata} <- opts |> Keyword.get(:metadata, %{}) |> Starts.to_json() do
        do_dry_run(module, Keyword.put(opts, :metadata, metadata))
      end
    end
  end

  defp do_dry_run(module, opts) do
    stale_preview_ids = list_preview_failure_ids(module.__migration_timestamp__())

    case run_dry_run(module, opts) do
      {:ok, _} = ok ->
        clear_stale_previews(stale_preview_ids, module)
        ok

      other ->
        other
    end
  end

  defp run_dry_run(module, opts) do
    case batch_dry_run(module, opts) do
      {:error, :timeout} = timeout ->
        record_preview_failure(module, @dry_run_timeout_message, ErrorShape.build(:query_timeout), opts)
        timeout

      result ->
        result
    end
  rescue
    error in [Postgrex.Error, DBConnection.ConnectionError] ->
      record_preview_failure(module, Messages.format_db_error(error), ErrorShape.build(error), opts)

      case Messages.classify_db_error(error) do
        :query_failed -> {:error, {:query_failed, Exception.message(error)}}
        class -> {:error, class}
      end
  catch
    :exit, {:timeout, _} = reason ->
      Logger.warning("Dry run exit (timeout) for #{inspect(module)}: #{inspect(reason)}")

      record_preview_failure(module, @dry_run_timeout_message, ErrorShape.build(:query_timeout), opts)

      {:error, :timeout}
  end

  def clear_stale_previews(ids, module) do
    delete_preview_failures(ids)
    :ok
  rescue
    error ->
      Logger.warning("Failed to clear stale :preview_failed rows for #{inspect(module)}: #{Exception.message(error)}")

      :ok
  catch
    :exit, reason ->
      Logger.warning("Failed to clear stale :preview_failed rows for #{inspect(module)} (exit): #{inspect(reason)}")

      :ok
  end

  defp record_preview_failure(module, message, error, opts) do
    if Keyword.get(opts, :record_failure, true), do: record_preview_failure(module, message, error)
  end

  defp record_preview_failure(module, message, error) do
    name = module |> Module.split() |> List.last()
    timestamp = module.__migration_timestamp__()
    now = DateTime.utc_now()

    Runs.create_run(%{
      migration_name: name,
      migration_timestamp: timestamp,
      status: :preview_failed,
      error_message: message,
      error: error,
      started_at: now,
      completed_at: now
    })
  rescue
    error ->
      Logger.warning("Failed to persist :preview_failed row for #{inspect(module)}: #{Exception.message(error)}")

      {:error, error}
  catch
    :exit, reason ->
      Logger.warning("Failed to persist :preview_failed row for #{inspect(module)} (exit): #{inspect(reason)}")

      {:error, reason}
  end

  def list_preview_failure_ids(timestamp) do
    from(r in Run,
      where: r.migration_timestamp == ^timestamp and r.status == :preview_failed,
      select: r.id
    )
    |> repo().all()
  end

  defp delete_preview_failures([]), do: {0, nil}

  defp delete_preview_failures(ids) do
    from(r in Run, where: r.id in ^ids)
    |> repo().delete_all()
  end

  defp batch_dry_run(module, opts) do
    case Keyword.fetch(opts, :budget_ms) do
      {:ok, budget_ms} -> budgeted_dry_run(module, opts, budget_ms)
      :error -> {:ok, compute_dry_run(module, opts, & &1.(timeout: module.query_timeout_ms()))}
    end
  end

  defp budgeted_dry_run(module, opts, budget_ms) do
    case Heron.ReadBudget.run(repo(), budget_ms, &compute_dry_run(module, opts, &1)) do
      {:ok, result} -> {:ok, result}
      {:error, :budget_exhausted} -> {:error, :timeout}
      {:error, {:exit, reason}} -> exit(reason)
      {:error, {:throw, value}} -> throw(value)
      {:error, exception} -> raise exception
    end
  end

  defp compute_dry_run(module, opts, step) do
    sample_size = Keyword.get(opts, :sample_size, @default_dry_run_sample_size)
    metadata = Keyword.get(opts, :metadata, %{})
    direction = Keyword.get(opts, :direction, :forward)
    run = %Run{metadata: metadata, direction: direction}
    query = Runs.direction_query(module, run)

    total_count = step.(&dry_run_count(module, run, query, &1))
    sample = step.(&dry_run_sample(module, query, sample_size, &1))

    %{total_count: total_count, sample: sample, sample_count: length(sample)}
  end

  defp dry_run_count(module, run, query, repo_opts) do
    if Util.exported?(module, :dry_run_total_count, 1) do
      module.dry_run_total_count(run)
    else
      repo().aggregate(query, :count, repo_opts)
    end
  end

  defp dry_run_sample(module, query, sample_size, repo_opts) do
    query
    |> maybe_order_dry_run_sample(module)
    |> limit(^sample_size)
    |> repo().all(repo_opts)
  end

  defp maybe_order_dry_run_sample(query, module) do
    case module.strategy() do
      :cursor -> order_by(query, [r], asc: r.id)
      :backfill -> query
    end
  end

  defp repo, do: Config.repo()
end
