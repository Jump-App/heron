defmodule Heron do
  @moduledoc """
  Batched, resumable, reversible data migrations for Ecto and Oban.

  This module is the public API for starting, stopping, resuming, reverting and inspecting
  migrations. See the README for setup, `Heron.Migration` for writing a migration, and
  `Heron.Config` for configuration.

  ## Starting, reverting and resuming

  Starting a migration forward:

    * requires each dependency to be applied: its latest run completed forward, or it is skipped.
      A reverted dependency doesn't count (`{:dependencies_incomplete, names}`);
    * is refused while a run is pending or running (`:already_running`), and after a completed
      forward run unless the migration is rerunnable (`:already_completed`);
    * continues an interrupted (failed or stopped) run's progress and metadata, and starts fresh
      after a completed or reverted run. Passing `:metadata` that differs from the interrupted
      run's also starts fresh, since its progress belongs to another scope.

  Reverting a migration (starting it in reverse):

    * needs it to be reversible, meaning it implements `reverse_query/1` and `reverse_batch/2`
      (`:not_reversible`);
    * needs a forward run that completed, failed or stopped, so a partly applied migration can be
      undone (`:not_completed`), and is refused once it's reverted (`:already_reverted`);
    * is blocked while any dependent is pending or running, and while a reversible dependent is
      applied or partly applied (`{:dependents_not_reverted, names}`). A migration this node's code
      doesn't include, such as one deployed to newer nodes first, is a dependent if one of its
      forward runs recorded this migration as a dependency, and blocks until its latest run is a
      completed revert;
    * is refused while a dependent that isn't reversible is applied or partly applied
      (`{:dependents_not_reversible, names}`), unless `revert/2` is given
      `allow_irreversible_dependents: true`. Dependents that are skipped, never ran, or are already
      reverted don't count;
    * runs with the forward run's metadata, unless `:metadata` is given;
    * is only ever started by hand. Automatic starts are always forward.

  Resuming continues a failed or stopped run in its own direction, so a half-finished revert
  resumes as a revert. Only a migration's latest run can be resumed.

  Starts are serialized with any concurrent start or revert of the migrations they depend on, so a
  child can't start while its parent is being reverted, or the other way round.
  """

  import Ecto.Query

  alias Heron.Config
  alias Heron.Cursor
  alias Heron.Dependencies
  alias Heron.DryRun
  alias Heron.Events
  alias Heron.Finalize
  alias Heron.Jobs
  alias Heron.Listing
  alias Heron.Messages
  alias Heron.Ownership
  alias Heron.Recovery
  alias Heron.Run
  alias Heron.Runs
  alias Heron.Starts

  require Logger

  @active_oban_states Oban.Job.unique_states(:incomplete) |> Enum.map(&Atom.to_string/1)

  @doc """
  The id of the last record a `:cursor` run processed, as `query/1` returned it, or `nil` before its
  first batch.

  Heron already resumes `query/1` after this id. Read it when the query bounds a page of its own,
  such as a subquery with a `limit`, that also has to start after the cursor. Accepts any map with a
  `:cursor`, so a migration's tests can call `query(%{cursor: nil})`.
  """
  @spec cursor(%{cursor: String.t() | nil}) :: integer() | binary() | nil
  def cursor(%{cursor: nil}), do: nil
  def cursor(%{cursor: cursor}), do: Cursor.decode!(cursor)

  @doc "The run with `id`, or `nil`. An id that isn't a valid run id returns `nil`."
  @spec get_run(term()) :: Run.t() | nil
  defdelegate get_run(id), to: Runs

  @doc false
  defdelegate get_run_by(attrs), to: Runs

  @doc """
  Runs, newest first. `filters` may contain `:status`, `:migration_timestamp` and `:limit` (the most
  runs to return).
  """
  @spec list_runs(map()) :: [Run.t()]
  defdelegate list_runs(filters \\ %{}), to: Runs

  @doc false
  defdelegate create_run(attrs), to: Runs

  @doc false
  defdelegate update_run(run, attrs), to: Runs

  @doc false
  @spec update_active_run(Run.t(), map()) ::
          {:ok, Run.t()} | {:terminal, Run.t()} | {:error, Ecto.Changeset.t()}
  defdelegate update_active_run(run, attrs), to: Ownership

  @doc false
  @spec mark_run_running(Run.t()) ::
          {:ok, Run.t()}
          | {:already_running, Run.t()}
          | {:terminal, Run.t()}
          | {:error, :not_found}
  defdelegate mark_run_running(run), to: Ownership

  @doc "The newest run of the migration with `timestamp`, not counting failed dry runs, or `nil`."
  defdelegate latest_run_for_timestamp(timestamp), to: Runs

  @doc false
  @spec log(Run.t(), Heron.RunLog.level(), String.t()) :: any()
  defdelegate log(run, level, message), to: Runs

  @doc "The newest `limit` log entries for `run`, oldest first."
  @spec list_log_entries(Run.t(), pos_integer()) :: [Heron.RunLog.entry()]
  defdelegate list_log_entries(run, limit \\ 100), to: Runs

  @doc "The registered migration module `run` belongs to, or `nil`."
  @spec migration_for(Run.t()) :: module() | nil
  defdelegate migration_for(run), to: Runs

  @doc false
  @spec completed?(module()) :: boolean()
  defdelegate completed?(module), to: Runs

  @doc false
  defdelegate begin_migration(module, opts \\ []), to: Starts

  @doc false
  @spec enqueue_finalize(Run.t()) :: {:ok, Oban.Job.t()} | {:error, term()}
  defdelegate enqueue_finalize(run), to: Finalize

  @doc """
  Starts `module` forward. Same as `begin_and_enqueue/2`.

  Options:

    * `:metadata` - the run's scope, a map passed to the migration's callbacks. A start continues an
      interrupted run's progress only when its metadata is the same.
    * `:origin` - where the run was started from, such as who started it, for your notifiers. It
      isn't passed to callbacks, isn't compared with an earlier run's, and isn't carried over to the
      next run.

  Both are stored as JSON, so they're read back with string keys, and values such as dates as
  strings.
  """
  @spec start(module(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def start(module, opts \\ []), do: begin_and_enqueue(module, Keyword.put(opts, :direction, :forward))

  @doc false
  @spec begin_and_enqueue(module(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def begin_and_enqueue(module, opts \\ []) do
    with :ok <- Ownership.check_oban_repo(),
         {:ok, run} <- guarded_begin(module, opts) do
      guarded_enqueue(run)
    end
  end

  defp guarded_begin(module, opts) do
    Starts.begin_migration(module, opts)
  rescue
    error ->
      Logger.warning("begin_migration raised for #{inspect(module)}: #{inspect(error)}",
        stacktrace: Exception.format(:error, error, __STACKTRACE__)
      )

      {:error, {:start_failed, Exception.message(error)}}
  catch
    kind, reason when kind in [:exit, :throw] ->
      Logger.warning("begin_migration #{kind} for #{inspect(module)}: #{inspect(reason)}")
      {:error, {:start_failed, "#{kind}: #{inspect(reason)}"}}
  end

  defp guarded_enqueue(run) do
    case Finalize.enqueue_finalize(run) do
      {:ok, _job} ->
        {:ok, run}

      {:error, reason} ->
        Logger.warning("Failed to enqueue finalize for #{run.migration_timestamp}: #{inspect(reason)}")
        Finalize.mark_finalize_failed(run, {:enqueue_failed, reason})
        {:error, {:enqueue_failed, reason}}
    end
  rescue
    error ->
      Logger.warning("enqueue_finalize raised for #{run.migration_timestamp}/#{run.id}: #{inspect(error)}",
        stacktrace: Exception.format(:error, error, __STACKTRACE__)
      )

      Finalize.mark_finalize_failed(run, {:enqueue_failed, error})
      {:error, {:enqueue_failed, Exception.message(error)}}
  catch
    kind, reason when kind in [:exit, :throw] ->
      Logger.warning("enqueue_finalize #{kind} for #{run.migration_timestamp}/#{run.id}: #{inspect(reason)}")
      Finalize.mark_finalize_failed(run, {:enqueue_failed, reason})
      {:error, {:enqueue_failed, reason}}
  end

  @doc false
  defdelegate finalize_run(run, module, opts \\ []), to: Finalize

  @doc """
  Runs `module` to completion in the current process, without Oban.

  It starts the run the same way `start/2` does, with the same checks (dependencies, an active
  run, a completed migration that isn't rerunnable) and the same resume and counting, then runs
  every batch here. `mix heron.migrate` uses it.

  Options: `:metadata`, the run's metadata, and `:on_event`, a function called with each event of
  the run: `{:started, run}`, `{:batch, run}` after every batch, `{:log, run, level, message}`, and
  one of `{:completed, run}`, `{:skipped, run}`, `{:stopped, run}` or `{:failed, run, message}`.

  While it runs, the run is kept fresh so `Heron.Jobs.ResumeOrphanedRuns` doesn't mistake it for
  an orphan. If this process dies, that heartbeat stops too, and the run is resumed through Oban
  once it has gone quiet. If the run is stopped, or the heartbeat can't reach the database for five
  minutes, this process is killed within one heartbeat (five seconds), even in the middle of a batch.
  """
  @spec run_now(module(), keyword()) :: :ok | {:error, term()}
  def run_now(module, opts \\ []) do
    {on_event, opts} = Keyword.pop(opts, :on_event, fn _event -> :ok end)
    {heartbeat_ms, opts} = Keyword.pop(opts, :heartbeat_ms, Ownership.heartbeat_ms())

    with {:ok, run} <- Starts.begin_migration(module, opts),
         {:ok, run} <- Ownership.with_heartbeat(run, heartbeat_ms, fn -> finalize_now(run, module, opts) end) do
      Heron.Runner.run(module, run, on_event, heartbeat_ms: heartbeat_ms)
    end
  end

  defp finalize_now(run, module, opts) do
    case Finalize.finalize_run(run, module, Keyword.put(opts, :enqueue, false)) do
      {:cancel, reason} -> {:error, reason}
      result -> result
    end
  rescue
    error ->
      Finalize.mark_finalize_failed(run, {:start_failed, Exception.message(error)})
      {:error, {:start_failed, Exception.message(error)}}
  catch
    kind, reason when kind in [:exit, :throw] ->
      Finalize.mark_finalize_failed(run, {:start_failed, "#{kind}: #{inspect(reason)}"})
      {:error, {:start_failed, "#{kind}: #{inspect(reason)}"}}
  end

  @doc false
  @spec mark_finalize_failed(Run.t(), term()) :: :ok
  defdelegate mark_finalize_failed(run, reason), to: Finalize

  @doc false
  def start_migration(module, opts \\ []) do
    with {:ok, run} <- Starts.begin_migration(module, opts) do
      Ownership.with_heartbeat(run, Ownership.heartbeat_ms(), fn ->
        Finalize.finalize_run(run, module, enqueue: false)
      end)
    end
  end

  @doc """
  A human-readable message for a start failure reason, as stored in a failed run's
  `error_message`. Useful for showing the same message in your own UI.
  """
  defdelegate friendly_count_error_message(reason), to: Messages

  @doc """
  Stops a `:running` or `:pending` run and cancels its Oban jobs.

  Cancelling the executing job terminates its worker, so a callback can be
  interrupted mid-statement.
  """
  @spec stop_run(Run.t()) :: {:ok, Run.t()} | {:error, :not_stoppable}
  def stop_run(%Run{id: id}) do
    result =
      repo().transact(fn ->
        case Runs.lock_run(id) do
          %Run{status: status} = current when status in [:running, :pending] ->
            current
            |> Run.changeset(%{status: :stopped, completed_at: DateTime.utc_now()})
            |> repo().update()

          %Run{status: :stopped} = already_stopped ->
            {:error, {:already_stopped, already_stopped}}

          _ ->
            {:error, :not_stoppable}
        end
      end)

    case result do
      {:ok, run} ->
        cancel_run_jobs(id)
        Runs.log(run, :info, "Migration stopped")
        Events.stopped(run)
        {:ok, run}

      {:error, {:already_stopped, run}} ->
        cancel_run_jobs(id)
        {:ok, run}

      {:error, _} ->
        {:error, :not_stoppable}
    end
  end

  defp cancel_run_jobs(run_id) do
    workers = [Jobs.worker_name(:finalize_run), Jobs.worker_name(:run_migration)]
    active_states = @active_oban_states

    query =
      from(j in Oban.Job,
        where: j.worker in ^workers,
        where: j.state in ^active_states,
        where: fragment("(?->>'run_id') = ?", j.args, ^to_string(run_id))
      )

    if Oban.whereis(Config.oban()), do: Oban.cancel_all_jobs(Config.oban(), query)
    :ok
  end

  @doc false
  @spec active?(Run.t()) :: boolean()
  defdelegate active?(run), to: Runs

  @doc false
  defdelegate any_running?(), to: Runs

  @doc false
  defdelegate any_active?(), to: Runs

  @doc false
  @spec list_orphaned_running_runs(non_neg_integer()) :: [Run.t()]
  defdelegate list_orphaned_running_runs(stale_after_seconds), to: Recovery

  @doc false
  @spec list_orphaned_pending_runs(non_neg_integer()) :: [Run.t()]
  defdelegate list_orphaned_pending_runs(stale_after_seconds), to: Recovery

  @doc false
  @spec recover_run(Run.t()) :: {:ok, Oban.Job.t()} | {:error, term()}
  defdelegate recover_run(observed), to: Recovery

  @doc """
  Resumes a `:failed` or `:stopped` run in its own direction: starts a new run with the same
  metadata that continues from its cursor and progress, then enqueues it.

  Only a migration's latest run can be resumed; an older one returns `{:error, :superseded}`, and a
  run that is neither failed nor stopped returns `{:error, :not_resumable}`. To run the migration
  with different metadata, start it with `start/2`, which begins from scratch.

  Options: `:origin`, where the new run was started from (see `start/2`).
  """
  @spec resume(Run.t(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def resume(run, opts \\ [])

  def resume(%Run{status: status} = run, opts) when status in [:failed, :stopped] do
    opts = [
      direction: run.direction,
      metadata: run.metadata || %{},
      origin: Keyword.get(opts, :origin, %{}),
      continuing: run.id
    ]

    case Runs.migration_for(run) do
      nil -> {:error, :unknown_migration}
      module -> begin_and_enqueue(module, opts)
    end
  end

  def resume(%Run{}, _opts), do: {:error, :not_resumable}

  @doc """
  Starts reverting `module`. See the reversal rules above.

  Options:

    * `:metadata` - the revert run's metadata (default: the forward run's);
    * `:origin` - where the revert was started from (see `start/2`);
    * `:allow_irreversible_dependents` - `true` to revert even though a dependent that can't be
      reverted is applied. Its changes stay in place on top of the reverted data.
  """
  @spec revert(module(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def revert(module, opts \\ []), do: begin_and_enqueue(module, Keyword.put(opts, :direction, :reverse))

  @doc """
  Every registered migration, oldest first, each as a map with its `:module`, `:timestamp`, `:name`,
  `:description`, `:strategy`, `:start_window`, `:latest_run`, `:dependencies`, whether it's
  `:applied` and `:startable`, and related flags.

  A migration whose callbacks raise while it's being listed has `:broken` set to the error message,
  `nil` for the values those callbacks give, and isn't startable; otherwise `:broken` is `nil`.
  """
  @spec list_migrations() :: [map()]
  defdelegate list_migrations(), to: Listing

  @doc """
  The `list_migrations/0` entry for a single timestamp, or `nil` when no
  migration is registered under it.

  Only the requested migration and its dependencies are queried, so this stays
  cheap regardless of how many migrations are registered.
  """
  defdelegate get_migration(timestamp), to: Listing

  @doc false
  @spec bucket_state(map()) :: :completed | :incomplete
  defdelegate bucket_state(migration), to: Listing

  @doc false
  @spec applied?(map()) :: boolean()
  defdelegate applied?(migration), to: Dependencies

  @doc """
  Previews `module` without changing anything: how many records its query matches, and a sample of
  them.

  Options:

    * `:sample_size` - how many records to sample (default 100);
    * `:metadata` - the metadata a run would have, for queries scoped by it;
    * `:direction` - `:reverse` to preview `reverse_query/1` (default `:forward`);
    * `:budget_ms` - the most time the whole preview may take; without it, each query is limited by
      the migration's `query_timeout_ms`;
    * `:record_failure` - `false` to not record a failed preview for the dashboard (default `true`).

  Returns `{:error, :timeout}` when the database is too slow, `{:error, :unavailable}` when it can't
  be reached, and `{:error, {:query_failed, message}}` with Postgres's message when the query
  itself fails.
  """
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
  defdelegate dry_run(module, opts \\ []), to: DryRun

  @doc """
  Formats a database exception (Postgrex.Error or DBConnection.ConnectionError,
  optionally wrapped in an exit tuple) into a human-readable migration-failure
  message.
  """
  @spec format_db_error(Exception.t() | {Exception.t(), list()} | term()) :: String.t()
  defdelegate format_db_error(error), to: Messages

  defp repo, do: Config.repo()
end
