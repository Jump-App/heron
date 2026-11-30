defmodule Heron.Starts do
  @moduledoc false

  import Ecto.Query

  alias Heron.Config
  alias Heron.Dependencies
  alias Heron.DryRun
  alias Heron.Events
  alias Heron.Migration
  alias Heron.Registry
  alias Heron.Run
  alias Heron.Runs
  alias Heron.Util

  @doc """
  Checks that `module` is a registered migration (`{:error, :not_registered}` otherwise), validates
  dependencies and the active-state guard, then inserts a `:pending`
  `Run` and clears any stale `:preview_failed` rows for the same
  timestamp.

  Synchronous and fast (a handful of queries), so a UI can call it and show the new
  `:pending` run immediately. Pair with `enqueue_finalize/1` (or use `start/2`) to
  complete the start.
  """
  def begin_migration(module, opts \\ []), do: begin(module, opts, false)

  # Begins `module` forward only if no run is active, deciding that and inserting the run under one
  # lock that every automatic start takes, so overlapping automatic starts can't each start one.
  @spec begin_when_idle(module()) :: {:ok, Run.t()} | {:error, term()}
  def begin_when_idle(module), do: begin(module, [], true)

  def begin(module, opts, when_idle?) do
    cond do
      not registered?(module) -> {:error, :not_registered}
      Util.exported?(module, :skip?, 0) and module.skip?() -> {:error, :skipped}
      true -> with :ok <- Migration.validate_settings(module), do: do_begin_migration(module, opts, when_idle?)
    end
  end

  # Workers find a run's migration by its timestamp, so a run can only make progress if the registry
  # resolves that timestamp to this module.
  defp registered?(module) do
    Registry.migration?(module) and
      Registry.get_by_timestamp(module.__migration_timestamp__()) == {module, module.__migration_timestamp__()}
  end

  defp do_begin_migration(module, opts, when_idle?) do
    timestamp = module.__migration_timestamp__()
    direction = Keyword.get(opts, :direction, :forward)
    stale_preview_ids = DryRun.list_preview_failure_ids(timestamp)

    repo().transact(fn ->
      with :ok <- check_idle(when_idle?, timestamp) do
        lock_start(module, direction)
        insert_run(module, timestamp, direction, opts)
      end
    end)
    |> case do
      {:ok, run} ->
        DryRun.clear_stale_previews(stale_preview_ids, module)
        # Invalidate other connected browsers so they see the new :pending row immediately,
        # rather than waiting for the run worker's first :started broadcast.
        Events.pending(run)
        {:ok, run}

      {:error, %Ecto.Changeset{errors: errors}} when is_list(errors) ->
        if Keyword.has_key?(errors, :migration_timestamp),
          do: {:error, :already_running},
          else: {:error, :start_failed}

      {:error, _reason} = error ->
        error
    end
  end

  # Starting forward checks a migration's dependencies, and reverting checks its dependents, before
  # inserting the run. Each parent has one lock, taken by its revert and by every child's start, so
  # those decide one after the other. A revert takes it without knowing the children, so a node whose
  # code lacks a newly deployed child still serializes with that child's start. Concurrent runs of
  # the same migration are already prevented by the unique index on active runs.
  defp lock_start(module, direction) do
    parents =
      if direction == :forward, do: Dependencies.dependency_timestamps(module), else: [module.__migration_timestamp__()]

    parents
    |> Enum.sort()
    |> Enum.each(&repo().query!("SELECT pg_advisory_xact_lock(hashtext($1))", ["heron:dependency:" <> &1]))
  end

  defp check_idle(false, _timestamp), do: :ok

  # An automatic start only starts a migration that has never run, and only while nothing else is
  # running, decided under the lock every automatic start takes.
  defp check_idle(true, timestamp) do
    repo().query!("SELECT pg_advisory_xact_lock(hashtext('heron:auto_start'))")

    cond do
      Runs.any_active?() -> {:error, :run_active}
      Runs.latest_run_for_timestamp(timestamp) -> {:error, :already_run}
      true -> :ok
    end
  end

  defp insert_run(module, timestamp, direction, opts) do
    newest_seen_id = newest_run_id(timestamp)
    previous_run = Runs.latest_run_for_timestamp(timestamp)
    rerun? = Util.exported?(module, :rerunnable?, 0) and module.rerunnable?()

    with {:ok, metadata} <-
           opts |> Keyword.get_lazy(:metadata, fn -> inherited_metadata(previous_run, direction) end) |> to_json(),
         {:ok, origin} <- opts |> Keyword.get(:origin, %{}) |> to_json(:invalid_origin),
         :ok <- check_continuing(previous_run, opts[:continuing]),
         :ok <- check_reversible(module, direction),
         :ok <- Dependencies.check_dependency_graph(module, direction, opts),
         :ok <- check_not_already_active(previous_run, direction, rerun?),
         {:ok, run} <-
           previous_run
           |> carried_progress(direction, metadata)
           |> Map.merge(%{
             migration_name: Util.short_name(module),
             migration_timestamp: timestamp,
             direction: direction,
             total_count: nil,
             dependency_timestamps: if(direction == :forward, do: Dependencies.dependency_timestamps(module), else: []),
             metadata: metadata,
             origin: origin
           })
           |> Runs.create_run(),
         :ok <- check_no_newer_run(timestamp, run, newest_seen_id) do
      {:ok, run}
    end
  end

  # The checks above read the migration's runs before inserting. A run started concurrently gets a
  # higher id; while it's active the unique index refuses this insert, and once it has committed
  # this check sees it. Either way, this start doesn't go ahead on what it read.
  defp check_no_newer_run(timestamp, %Run{id: id}, newest_seen_id) do
    newer =
      from(r in Run,
        where: r.migration_timestamp == ^timestamp and r.status != :preview_failed,
        where: r.id != ^id and r.id > ^(newest_seen_id || 0)
      )

    if repo().exists?(newer), do: {:error, :superseded}, else: :ok
  end

  defp newest_run_id(timestamp) do
    from(r in Run,
      where: r.migration_timestamp == ^timestamp and r.status != :preview_failed,
      select: max(r.id)
    )
    |> repo().one()
  end

  defp check_reversible(_module, :forward), do: :ok

  defp check_reversible(module, :reverse) do
    if Migration.reversible?(module) do
      :ok
    else
      {:error, :not_reversible}
    end
  end

  defp check_not_already_active(previous_run, :forward, rerun?) do
    if match?(%Run{status: status} when status in [:running, :pending], previous_run) do
      {:error, :already_running}
    else
      check_forward_after_run(previous_run, rerun?)
    end
  end

  defp check_not_already_active(previous_run, :reverse, _rerun?) do
    case previous_run do
      %Run{status: status} when status in [:running, :pending] ->
        {:error, :already_running}

      %Run{status: status, direction: :forward}
      when status in [:completed, :stopped, :failed] ->
        :ok

      %Run{status: :completed, direction: :reverse} ->
        {:error, :already_reverted}

      %Run{direction: :reverse} ->
        :ok

      _ ->
        {:error, :not_completed}
    end
  end

  defp check_forward_after_run(previous_run, rerun?) do
    case previous_run do
      %Run{status: :completed, direction: :forward} ->
        if rerun?, do: :ok, else: {:error, :already_completed}

      _ ->
        :ok
    end
  end

  # A start continues a failed or stopped run in the same direction only within the same scope: its
  # cursor and counters mean nothing for a query that selects other records.
  defp carried_progress(%Run{status: status, direction: direction, metadata: previous} = run, direction, metadata)
       when status in [:failed, :stopped] do
    if (previous || %{}) == metadata do
      Map.take(run, [:cursor, :batches_processed, :records_processed, :before_run_completed_at])
    else
      carried_progress(nil, direction, metadata)
    end
  end

  defp carried_progress(_run, _direction, _metadata),
    do: %{cursor: nil, batches_processed: 0, records_processed: 0, before_run_completed_at: nil}

  # A run continuing in its own direction keeps its scope, and so does a revert of a forward run.
  defp inherited_metadata(%Run{status: status, direction: direction, metadata: metadata}, direction)
       when status in [:failed, :stopped] do
    metadata || %{}
  end

  defp inherited_metadata(%Run{direction: :forward, metadata: metadata}, :reverse), do: metadata || %{}
  defp inherited_metadata(_run, _direction), do: %{}

  # Metadata and origin are stored as JSON, so they're given to callbacks and notifiers, and
  # metadata is compared with a previous run's, in the form they're read back in.
  def to_json(map, error \\ :invalid_metadata)

  def to_json(map, error) when is_map(map) do
    {:ok, map |> Jason.encode!() |> Jason.decode!()}
  rescue
    exception -> {:error, {error, Exception.message(exception)}}
  end

  def to_json(other, error), do: {:error, {error, "expected a map, got: #{inspect(other)}"}}

  # Resuming names the run it continues, so a run started since then refuses the resume.
  defp check_continuing(_previous_run, nil), do: :ok
  defp check_continuing(%Run{id: id}, id), do: :ok
  defp check_continuing(_previous_run, _id), do: {:error, :superseded}

  defp repo, do: Config.repo()
end
