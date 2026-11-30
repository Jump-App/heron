defmodule Heron.Runner do
  @moduledoc false

  import Ecto.Query

  alias Heron.Config
  alias Heron.ErrorShape
  alias Heron.Events
  alias Heron.Finalize
  alias Heron.Ownership
  alias Heron.Registry
  alias Heron.Run, as: MigrationRun
  alias Heron.Util

  require Logger

  # Outlives the transaction's statement_timeout so Postgres cancels the statement
  # rather than the client dropping the connection.
  @client_margin_ms to_timeout(second: 30)

  @type on_log :: (MigrationRun.t(), :info | :warning | :error, String.t() -> any())

  @type event ::
          {:started, MigrationRun.t()}
          | {:batch, MigrationRun.t()}
          | {:completed, MigrationRun.t()}
          | {:failed, MigrationRun.t(), String.t()}
          | {:skipped, MigrationRun.t()}
          | {:stopped, MigrationRun.t()}
          | {:log, MigrationRun.t(), :info | :warning | :error, String.t()}

  @doc false
  @spec default_on_log() :: on_log()
  def default_on_log, do: &Heron.log/3

  @doc """
  Runs a migration to completion, looping through batches synchronously.

  Calls `on_event` after each lifecycle event. Returns `:ok` on success
  or `{:error, reason}` on failure. A callback that raises, exits or throws fails the run.

  While it runs, the run is kept fresh every `:heartbeat_ms` (default five seconds), so recovery
  doesn't take it for an orphan. If the run is stopped or given to another job, this process is
  killed within one heartbeat, even in the middle of a callback.
  """
  @spec run(module(), MigrationRun.t(), (event() -> any()), keyword()) :: :ok | {:error, term()}
  def run(module, run, on_event \\ fn _ -> :ok end, opts \\ []) do
    heartbeat =
      Heron.Heartbeat.start(fn -> Ownership.beat(run) end, Keyword.get(opts, :heartbeat_ms, Ownership.heartbeat_ms()))

    try do
      run_to_completion(module, run, on_event, logging_to(on_event))
    after
      Heron.Heartbeat.stop(heartbeat)
    end
  rescue
    exception ->
      fail_after_crash(run, "Run crashed: #{Exception.message(exception)}", ErrorShape.build(exception), on_event)
  catch
    kind, reason when kind in [:exit, :throw] ->
      fail_after_crash(run, "Run crashed: #{kind}: #{inspect(reason)}", ErrorShape.build({kind, reason}), on_event)
  end

  # Fails the run as this process held it, so a run since handed to another job is left alone.
  defp fail_after_crash(run, message, error, on_event) do
    case Heron.get_run(run.id) do
      %MigrationRun{status: status} = current when status in [:pending, :running] ->
        owned = %{current | oban_job_id: run.oban_job_id, oban_job_attempt: run.oban_job_attempt}

        case fail_run(owned, message, logging_to(on_event), error) do
          {:ok, failed} ->
            Events.failed(failed, message)
            on_event.({:failed, failed, message})

          {:terminal, _run} ->
            :ok
        end

      _ ->
        :ok
    end

    {:error, message}
  end

  defp logging_to(on_event) do
    fn run, level, message ->
      Heron.log(run, level, message)
      on_event.({:log, run, level, message})
    end
  end

  defp run_to_completion(module, run, on_event, on_log) do
    case check_skip(module, run, on_log) do
      {:skipped, run} ->
        Events.completed(run)
        on_event.({:skipped, run})
        :ok

      {:terminal, run} ->
        finish_terminal(run, on_event)

      :continue ->
        case mark_running(run, on_log) do
          {:terminal, terminal} ->
            finish_terminal(terminal, on_event)

          {:error, :not_found} ->
            {:error, :not_found}

          {:ok, run} ->
            on_event.({:started, run})

            case maybe_before_run(module, run, on_log) do
              {:ok, run} ->
                batch_loop(module, run, on_event, on_log)

              {:terminal, terminal} ->
                finish_terminal(terminal, on_event)

              {:error, reason} ->
                message = "before_run failed: #{inspect(reason)}"

                case fail_run(run, message, on_log, ErrorShape.build(reason, hook: :before_run)) do
                  {:terminal, terminal_run} ->
                    finish_terminal(terminal_run, on_event)

                  {:ok, failed_run} ->
                    Events.failed(failed_run, message)
                    on_event.({:failed, failed_run, message})
                    {:error, message}
                end
            end
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Executes a single batch for the given migration.

  Returns `{:continue, run, batch_ids}` if more batches remain, where `batch_ids` holds each
  record's `:id` (integers as strings), or the record itself when it has no `:id`;
  `{:done, run}` if the migration is complete, or `{:error, reason}` on failure.
  """
  @spec execute_batch(module(), MigrationRun.t(), on_log()) ::
          {:continue, MigrationRun.t(), [term()]}
          | {:done, MigrationRun.t()}
          | {:terminal, MigrationRun.t()}
          | {:error, MigrationRun.t(), String.t()}
  def execute_batch(module, run, on_log \\ default_on_log()) do
    if_active(run, fn -> run_batch(module, run, on_log) end)
  rescue
    error in [Postgrex.Error, DBConnection.ConnectionError] ->
      message = Heron.format_db_error(error)
      shape = ErrorShape.build(error, at_record: run.records_processed)
      log_batch_failure(module, run, shape, __STACKTRACE__)
      terminal_or_failed(run, message, on_log, shape)
  catch
    :exit, {:timeout, _} ->
      message =
        "Database query timed out. Consider increasing query_timeout_ms or reducing batch_size for this migration."

      shape = ErrorShape.build(:query_timeout)
      log_batch_failure(module, run, shape, __STACKTRACE__)
      terminal_or_failed(run, message, on_log, shape)
  end

  defp log_batch_failure(module, run, %{"kind" => kind}, stacktrace) do
    Logger.error(
      "Data migration #{inspect(module)} batch failed: #{kind}\n#{Exception.format_stacktrace(stacktrace)}",
      job_id: run.oban_job_id,
      run_id: run.id
    )
  end

  defp run_batch(module, run, on_log) do
    case Heron.Migration.validate_settings(module) do
      :ok ->
        run_valid_batch(module, run, on_log)

      {:error, reason} ->
        terminal_or_failed(run, Heron.friendly_count_error_message(reason), on_log, ErrorShape.build(reason))
    end
  end

  defp run_valid_batch(module, run, on_log) do
    batch_size = module.batch_size()
    strategy = module.strategy()

    records =
      run
      |> migration_query(module, strategy)
      |> limit(^batch_size)
      |> Config.repo().all(timeout: module.query_timeout_ms())

    if records == [] do
      case complete(module, run, on_log) do
        {:ok, run} ->
          {:done, run}

        {:terminal, run} ->
          {:terminal, run}

        {:error, run, message} ->
          {:error, run, message}

        {:error, reason} ->
          {:error, run, "Failed to complete migration: #{inspect(reason)}"}
      end
    else
      # Computed before the batch runs, so a record the cursor can't hold fails the run before any
      # of the batch's changes are made.
      cursor = if strategy == :cursor, do: next_cursor!(records)

      case run_batch_records(module, run, records, cursor, on_log) do
        {:continue, run} -> check_runaway(module, run, batch_ids(records), on_log)
        other -> other
      end
    end
  end

  defp finish_terminal(%MigrationRun{status: :completed} = run, on_event) do
    on_event.({:completed, run})
    :ok
  end

  defp finish_terminal(%MigrationRun{status: :stopped} = run, on_event) do
    on_event.({:stopped, run})
    {:error, "Migration was stopped"}
  end

  defp finish_terminal(%MigrationRun{status: status} = run, on_event) when status in [:pending, :running] do
    message = "Run #{run.id} was taken over by job #{run.oban_job_id}"
    on_event.({:failed, run, message})
    {:error, message}
  end

  defp finish_terminal(%MigrationRun{status: status} = run, on_event) do
    message = run.error_message || "Migration #{status}"
    on_event.({:failed, run, message})
    {:error, message}
  end

  # Callbacks write application data, so each one starts only while this run's owner still owns it.
  # One already running when the run is stopped or taken over is ended by the owner's heartbeat.
  defp if_active(run, fun) do
    if Ownership.owned?(run) do
      fun.()
    else
      {:terminal, Heron.get_run(run.id)}
    end
  end

  defp terminal_or_failed(run, message, on_log, error) do
    case fail_run(run, message, on_log, error) do
      {:ok, run} -> {:error, run, message}
      {:terminal, _} = terminal -> terminal
    end
  end

  defp migration_query(run, module, :cursor) do
    query = direction_query(module, run)

    if Ecto.Queryable.to_query(query).order_bys != [] do
      raise ArgumentError,
            "#{inspect(module)} uses the :cursor strategy, which orders records by :id. " <>
              "Its query/1 must not include its own order_by — remove it, or switch to the :backfill strategy."
    end

    query
    |> apply_cursor(run.cursor)
    |> order_by([r], asc: r.id)
  end

  defp migration_query(run, module, :backfill) do
    direction_query(module, run)
  end

  defp direction_query(module, %MigrationRun{direction: :reverse} = run), do: module.reverse_query(run)
  defp direction_query(module, run), do: module.query(run)

  defp run_migrate_batch(module, %MigrationRun{direction: :reverse} = run, records),
    do: module.reverse_batch(records, run)

  defp run_migrate_batch(module, run, records), do: module.migrate_batch(records, run)

  # A node that doesn't have a migration's code yet (during a rolling deploy) waits for one that does,
  # for up to an hour from when the job was first enqueued, rather than failing the run. A snoozed job
  # keeps its row, so `inserted_at` measures that on every Oban version.
  @missing_module_snooze_seconds 60
  @missing_module_wait_seconds 3600

  @doc false
  @spec resolve_module_for_job(MigrationRun.t(), Oban.Job.t()) ::
          {:ok, module()} | {:snooze, pos_integer()} | {:cancel, String.t()}
  def resolve_module_for_job(run, %Oban.Job{inserted_at: inserted_at}) do
    case resolve_module(run) do
      {:ok, module} ->
        {:ok, module}

      {:error, reason} ->
        waited = if inserted_at, do: DateTime.diff(DateTime.utc_now(), inserted_at), else: 0
        if waited < @missing_module_wait_seconds, do: {:snooze, @missing_module_snooze_seconds}, else: {:cancel, reason}
    end
  end

  @doc false
  @spec resolve_module(MigrationRun.t()) :: {:ok, module()} | {:error, String.t()}
  def resolve_module(run) do
    Registry.get_by_timestamp(run.migration_timestamp)
    |> case do
      {module, _ts} -> {:ok, module}
      nil -> {:error, "No migration module found for timestamp #{run.migration_timestamp}"}
    end
  end

  @doc false
  @spec check_skip(module(), MigrationRun.t(), on_log()) ::
          {:skipped, MigrationRun.t()} | {:terminal, MigrationRun.t()} | :continue | {:error, term()}
  def check_skip(module, run, on_log \\ default_on_log()) do
    if Util.exported?(module, :skip?, 0) do
      if_active(run, fn -> apply_skip(module, run, on_log) end)
    else
      :continue
    end
  end

  defp apply_skip(module, run, on_log) do
    if module.skip?() do
      case Heron.update_active_run(run, %{status: :completed, completed_at: DateTime.utc_now()}) do
        {:ok, run} ->
          on_log.(run, :info, "Migration skipped")
          {:skipped, run}

        {:terminal, _} = terminal ->
          terminal

        {:error, reason} ->
          on_log.(run, :error, "Failed to mark migration as skipped: #{inspect(reason)}")
          {:error, reason}
      end
    else
      :continue
    end
  end

  @doc false
  @spec mark_running(MigrationRun.t(), on_log()) ::
          {:ok, MigrationRun.t()} | {:terminal, MigrationRun.t()} | {:error, :not_found}
  def mark_running(%MigrationRun{} = run, on_log \\ default_on_log()) do
    case Heron.mark_run_running(run) do
      {:ok, started} ->
        on_log.(started, :info, "Migration started")
        Events.started(started)
        {:ok, started}

      {:already_running, current} ->
        {:ok, current}

      {:terminal, terminal} ->
        {:terminal, terminal}

      {:error, :not_found} ->
        {:error, :not_found}
    end
  end

  @doc false
  @spec maybe_before_run(module(), MigrationRun.t(), on_log()) ::
          {:ok, MigrationRun.t()} | {:terminal, MigrationRun.t()} | {:error, term()}
  def maybe_before_run(_module, %MigrationRun{before_run_completed_at: %DateTime{}} = run, _on_log), do: {:ok, run}

  def maybe_before_run(module, run, on_log) do
    if Util.exported?(module, :before_run, 1) do
      run_before_run(module, run, on_log)
    else
      {:ok, run}
    end
  end

  def maybe_before_run(module, run), do: maybe_before_run(module, run, default_on_log())

  defp run_before_run(module, run, on_log) do
    resume? = run.batches_processed > 0
    on_log.(run, :info, "Running before_run hook (resume: #{resume?})")

    try do
      if_active(run, fn ->
        module.before_run(%{run | metadata: Map.put(run.metadata || %{}, "resume", resume?)})
      end)
    catch
      :error, exception -> {:error, "raised #{exception.__struct__}: #{Exception.message(exception)}"}
      :exit, reason -> {:error, "exit: #{inspect(reason)}"}
      :throw, value -> {:error, "throw: #{inspect(value)}"}
    else
      :ok -> mark_before_run_completed(run)
      {:terminal, _terminal} = terminal -> terminal
      {:error, _reason} = error -> error
    end
  end

  # The run is read again under the update's lock, so the first batch sees what the hook stored.
  defp mark_before_run_completed(run) do
    case Heron.update_active_run(run, %{before_run_completed_at: DateTime.utc_now()}) do
      {:ok, run} -> {:ok, run}
      {:terminal, _} = terminal -> terminal
      {:error, reason} -> {:error, {:mark_before_run_completed_failed, reason}}
    end
  end

  defp batch_loop(module, run, on_event, on_log) do
    case execute_batch(module, run, on_log) do
      {:continue, run, _batch_ids} ->
        Events.batch(run)
        on_event.({:batch, run})

        throttle_ms = module.throttle_ms()
        Process.sleep(throttle_ms)

        batch_loop(module, run, on_event, on_log)

      {:done, run} ->
        Events.completed(run)
        on_event.({:completed, run})
        :ok

      {:terminal, run} ->
        finish_terminal(run, on_event)

      {:error, run, message} ->
        Events.failed(run, message)
        on_event.({:failed, run, message})
        {:error, message}
    end
  end

  defp run_batch_records(module, run, records, cursor, on_log) do
    query_timeout_ms = module.query_timeout_ms()
    verify? = verify_batch?(module, run)

    result =
      if Util.exported?(module, :batch_transaction?, 0) and module.batch_transaction?() do
        repo = Config.repo()

        repo.transaction(
          fn ->
            repo.query!("SELECT set_config('statement_timeout', $1, true)", ["#{query_timeout_ms}ms"])

            case apply_batch(module, run, records, verify?: verify?) do
              :ok -> :ok
              {:error, reason} -> repo.rollback(reason)
            end
          end,
          timeout: query_timeout_ms + @client_margin_ms
        )
        |> case do
          {:ok, _} -> :ok
          {:error, _} = error -> error
        end
      else
        apply_batch(module, run, records, verify?: verify?)
      end

    case result do
      :ok ->
        batch_count = length(records)

        update_attrs = %{
          batches_processed: run.batches_processed + 1,
          records_processed: run.records_processed + batch_count
        }

        update_attrs = if cursor, do: Map.put(update_attrs, :cursor, cursor), else: update_attrs

        case Heron.update_active_run(run, update_attrs) do
          {:terminal, _} = terminal ->
            terminal

          {:ok, run} ->
            on_log.(
              run,
              :info,
              "Batch #{run.batches_processed} processed (#{batch_count} records#{if(verify?, do: ", verified")})"
            )

            {:continue, run}

          {:error, reason} ->
            message = "Failed to update run after batch: #{inspect(reason)}"
            terminal_or_failed(run, message, on_log, ErrorShape.build(reason, hook: :update_run))
        end

      {:error, :not_owner} ->
        {:terminal, Heron.get_run(run.id)}

      {:error, {:verify_failed, reason}} ->
        message = "verify failed for batch #{run.batches_processed + 1}: #{describe_verify_failure(reason)}"
        error = ErrorShape.build(reason, hook: :verify, at_record: run.records_processed)
        terminal_or_failed(run, message, on_log, error)

      {:error, reason} ->
        message = "Batch failed: #{inspect(reason)}"
        error = ErrorShape.build(reason, at_record: run.records_processed)
        terminal_or_failed(run, message, on_log, error)
    end
  end

  defp apply_batch(module, run, records, opts) do
    opts = Keyword.validate!(opts, [:verify?])
    verify? = Keyword.get(opts, :verify?, false)

    with :ok <- check_owned(run),
         :ok <- run_migrate_batch(module, run, records) do
      if verify? do
        with :ok <- check_owned(run), do: run_verify(module, records)
      else
        :ok
      end
    end
  end

  defp check_owned(run), do: if(Ownership.owned?(run), do: :ok, else: {:error, :not_owner})

  defp verify_batch?(_module, %MigrationRun{direction: :reverse}), do: false

  defp verify_batch?(module, run) do
    case Util.exported?(module, :batches_to_verify, 0) && module.batches_to_verify() do
      n when is_integer(n) -> run.batches_processed < n
      _ -> false
    end
  end

  defp run_verify(module, records) do
    case module.verify(records) do
      :ok -> :ok
      {:error, reason} -> {:error, {:verify_failed, reason}}
      other -> {:error, {:verify_failed, {:unexpected_return, other}}}
    end
  rescue
    exception -> {:error, {:verify_failed, exception}}
  catch
    :exit, reason -> {:error, {:verify_failed, {:exit, reason}}}
    :throw, value -> {:error, {:verify_failed, {:throw, value}}}
  end

  defp describe_verify_failure(%{__exception__: true} = exception) do
    "raised #{inspect(exception.__struct__)}: #{Exception.message(exception)}"
  end

  defp describe_verify_failure(reason), do: inspect(reason)

  defp check_runaway(module, run, batch_ids, on_log) do
    with {:ok, run} <- count_appeared_records(module, run, on_log) do
      if runaway?(module, run) do
        message = runaway_message(module, run)
        terminal_or_failed(run, message, on_log, ErrorShape.build(:runaway, at_record: run.records_processed))
      else
        {:continue, run, batch_ids}
      end
    end
  end

  # A run that matched no records when it started has no bound to check against, so once records
  # appear it counts again and is bounded by what it found.
  defp count_appeared_records(module, %MigrationRun{total_count: 0} = run, on_log) do
    total_count =
      case Finalize.recount(module, run) do
        {:ok, remaining} when is_integer(remaining) ->
          run.records_processed - run.records_baseline + remaining

        _failed ->
          on_log.(
            run,
            :warning,
            "Records appeared after the run counted none, and counting them failed, so runaway protection is off for this run"
          )

          nil
      end

    case Heron.update_active_run(run, %{total_count: total_count}) do
      {:ok, run} ->
        {:ok, run}

      {:terminal, _run} = terminal ->
        terminal

      {:error, reason} ->
        terminal_or_failed(run, "Failed to store the run's count: #{inspect(reason)}", on_log, ErrorShape.build(reason))
    end
  end

  defp count_appeared_records(_module, run, _on_log), do: {:ok, run}

  defp runaway?(module, %MigrationRun{total_count: total_count} = run)
       when is_integer(total_count) and total_count > 0 do
    case module.max_records_factor() do
      nil -> false
      factor -> run.records_processed - run.records_baseline > total_count * factor
    end
  end

  defp runaway?(_module, _run), do: false

  defp runaway_message(module, run) do
    {batch_callback, query_callback} = runaway_callbacks(run)

    "Stopped after processing #{run.records_processed - run.records_baseline} records, more than " <>
      "#{module.max_records_factor()}x the #{run.total_count} records that matched at start. " <>
      "This usually means #{batch_callback} is not consuming its records: the ones it skips still " <>
      "match #{query_callback}, so the same batch is fetched every time. Exclude records that " <>
      "#{batch_callback} cannot process from #{query_callback}, or set max_records_factor: nil if " <>
      "this migration is expected to process more records than matched at start."
  end

  defp runaway_callbacks(%MigrationRun{direction: :reverse}), do: {"reverse_batch/2", "reverse_query/1"}
  defp runaway_callbacks(_run), do: {"migrate_batch/2", "query/1"}

  defp complete(module, run, on_log) do
    case if_active(run, fn -> maybe_after_run(module, run, on_log) end) do
      {:terminal, terminal_run} ->
        {:terminal, terminal_run}

      :ok ->
        case Heron.update_active_run(run, %{
               status: :completed,
               completed_at: DateTime.utc_now()
             }) do
          {:terminal, _} = terminal ->
            terminal

          {:ok, run} ->
            on_log.(run, :info, "Migration completed (#{run.records_processed} records total)")
            {:ok, run}

          {:error, reason} ->
            on_log.(run, :error, "Failed to mark migration as completed: #{inspect(reason)}")
            {:error, reason}
        end

      {:error, reason} ->
        message = "after_run failed: #{inspect(reason)}"
        terminal_or_failed(run, message, on_log, ErrorShape.build(reason, hook: :after_run))
    end
  end

  @doc false
  @spec fail_run(MigrationRun.t(), String.t(), on_log(), ErrorShape.t()) ::
          {:ok, MigrationRun.t()} | {:terminal, MigrationRun.t()}
  def fail_run(%MigrationRun{} = run, message, on_log, error) when is_map(error) do
    Heron.update_active_run(run, %{
      status: :failed,
      error_message: message,
      error: error,
      completed_at: DateTime.utc_now()
    })
    |> case do
      {:ok, failed} ->
        on_log.(failed, :error, message)
        {:ok, failed}

      {:terminal, _} = terminal ->
        terminal
    end
  end

  defp apply_cursor(query, nil), do: query

  defp apply_cursor(query, cursor) do
    where(query, [r], r.id > ^decode_cursor(cursor))
  end

  defp maybe_after_run(module, run, on_log) do
    if Util.exported?(module, :after_run, 1) do
      on_log.(run, :info, "Running after_run hook")

      try do
        module.after_run(run)
      catch
        :error, exception ->
          {:error, "raised #{exception.__struct__}: #{Exception.message(exception)}"}

        :exit, reason ->
          {:error, "exit: #{inspect(reason)}"}

        :throw, value ->
          {:error, "throw: #{inspect(value)}"}
      end
    else
      :ok
    end
  end

  # The cursor is the last processed id as JSON, so an integer id (`123`) and a text id that looks like
  # one (`"001"`) come back as the type they were. A schemaless query returns a uuid column as its 16
  # raw bytes, which JSON can't hold, so a binary that isn't printable text is stored base64-encoded
  # and decoded back to the same bytes.
  defp encode_cursor(id) when is_binary(id) do
    if String.printable?(id), do: Jason.encode!(id), else: Jason.encode!(%{"b64" => Base.encode64(id)})
  end

  defp encode_cursor(id), do: Jason.encode!(id)

  defp decode_cursor(cursor) do
    with {:ok, decoded} <- Jason.decode(cursor),
         {:ok, id} <- cursor_id(decoded) do
      id
    else
      _invalid -> raise ArgumentError, "the run's cursor #{inspect(cursor)} isn't one Heron wrote"
    end
  end

  defp cursor_id(id) when is_integer(id) or is_binary(id), do: {:ok, id}
  defp cursor_id(%{"b64" => encoded}) when is_binary(encoded), do: Base.decode64(encoded)
  defp cursor_id(_decoded), do: :error

  defp batch_ids(records) do
    Enum.map(records, fn
      %{id: id} -> stringify_id(id)
      id when is_binary(id) or is_integer(id) -> stringify_id(id)
      record -> record
    end)
  end

  defp stringify_id(id) when is_integer(id), do: to_string(id)
  defp stringify_id(id), do: id

  defp next_cursor!(records) do
    records |> Enum.map(&record_id!/1) |> List.last() |> encode_cursor()
  end

  defp record_id!(%{id: id}), do: id
  defp record_id!(id) when is_binary(id) or is_integer(id), do: id

  defp record_id!(other) do
    raise "Cannot extract ID from record: #{inspect(other)}. A :cursor migration's query must return records with an :id field."
  end
end
