defmodule Heron.Listing do
  @moduledoc false

  import Ecto.Query

  alias Heron.Config
  alias Heron.Dependencies
  alias Heron.Migration
  alias Heron.Registry
  alias Heron.Run
  alias Heron.Runs
  alias Heron.Util

  @spec list_migrations() :: [map()]
  def list_migrations do
    registered = Registry.list()

    build_entries(registered, Enum.map(registered, fn {_module, ts} -> ts end))
  end

  def get_migration(timestamp) do
    registered = Registry.list()

    case Enum.find(registered, fn {_module, ts} -> ts == timestamp end) do
      nil ->
        nil

      {module, _ts} = entry ->
        dependency_timestamps =
          registered
          |> Map.new(fn {mod, ts} -> {mod, ts} end)
          |> dependency_timestamps_for(module)

        [migration] = build_entries([entry], [timestamp | dependency_timestamps], registered)
        migration
    end
  end

  defp dependency_timestamps_for(by_module, module) do
    case Dependencies.dependencies_for(module) do
      {:ok, deps} -> Enum.flat_map(deps, &List.wrap(Map.get(by_module, &1)))
      {:error, _reason} -> []
    end
  end

  defp build_entries(entries, run_timestamps, registered \\ nil) do
    latest_runs = Runs.latest_runs_for_timestamps(run_timestamps)
    latest_preview_errors = latest_preview_errors_for_timestamps(run_timestamps, latest_runs)
    by_module = Map.new(registered || entries, fn {module, ts} -> {module, ts} end)

    entries
    |> Enum.map(fn {module, timestamp} ->
      base = %{
        module: module,
        timestamp: timestamp,
        strategy: nil,
        name: Util.short_name(module),
        description: nil,
        owner: nil,
        start_window: nil,
        latest_run: Map.get(latest_runs, timestamp),
        latest_preview_error: Map.get(latest_preview_errors, timestamp),
        broken: nil,
        skipped: false,
        rerunnable: false,
        reversible: false,
        dependencies: []
      }

      Map.merge(base, entry_callbacks(module, by_module, latest_runs))
    end)
    |> Enum.map(fn m -> Map.merge(m, %{applied: Dependencies.applied?(m), bucket_state: bucket_state(m)}) end)
    |> mark_startable()
  end

  # A migration's own callbacks can raise. Such a migration is listed as broken, with the error,
  # instead of taking the whole listing down; its runs can still be stopped or resumed.
  defp entry_callbacks(module, by_module, latest_runs) do
    case Dependencies.dependencies_for(module) do
      {:error, {:unreadable_dependencies, message}} ->
        %{broken: "dependencies/0 failed: #{message}"}

      dependencies ->
        %{
          strategy: module.strategy(),
          description: module.description(),
          owner: if(Util.exported?(module, :owner, 0), do: module.owner()),
          start_window: if(Util.exported?(module, :start_window, 0), do: module.start_window()),
          skipped: Util.callback?(module, :skip?),
          rerunnable: Util.callback?(module, :rerunnable?),
          reversible: Migration.reversible?(module),
          dependencies: resolve_dependencies(dependencies, by_module, latest_runs)
        }
    end
  rescue
    exception -> %{broken: Exception.message(exception)}
  catch
    kind, reason when kind in [:exit, :throw] -> %{broken: "#{kind}: #{inspect(reason)}"}
  end

  @doc """
  Which Completed/Incomplete bucket a migration belongs to — the shared read model for the
  admin filter and the mix task. Applied (see `applied?/1`) → `:completed`; otherwise
  `:incomplete`. Reverted runs are `:incomplete` because they are not applied.
  """
  @spec bucket_state(map()) :: :completed | :incomplete
  def bucket_state(migration), do: if(Dependencies.applied?(migration), do: :completed, else: :incomplete)

  defp resolve_dependencies(dependencies, by_module, latest_runs) do
    case dependencies do
      {:ok, deps} ->
        Enum.map(deps, fn dep ->
          case Map.fetch(by_module, dep) do
            {:ok, ts} ->
              run = Map.get(latest_runs, ts)
              dep_skipped = Dependencies.skipped_dependency?(dep)

              status =
                cond do
                  dep_skipped -> :skipped
                  run -> run.status
                  true -> nil
                end

              direction = if(run, do: run.direction)

              %{
                module: dep,
                name: Util.short_name(dep),
                timestamp: ts,
                status: status,
                direction: direction,
                applied: dep_skipped or Dependencies.dependency_applied?(dep, run),
                known: true
              }

            :error ->
              Dependencies.dependency_placeholder(dep, :unknown)
          end
        end)

      {:error, {:unknown_dependencies, names}} ->
        Enum.map(names, &Dependencies.dependency_placeholder(&1, :unknown))

      {:error, {:invalid_dependencies, messages}} ->
        Enum.map(messages, &Dependencies.dependency_placeholder(&1, :invalid))
    end
  end

  defp latest_preview_errors_for_timestamps([], _latest_runs), do: %{}

  defp latest_preview_errors_for_timestamps(timestamps, latest_runs) do
    previews =
      from(r in Run,
        where: r.migration_timestamp in ^timestamps and r.status == :preview_failed,
        distinct: r.migration_timestamp,
        order_by: [asc: r.migration_timestamp, desc: r.id]
      )
      |> repo().all()

    previews
    |> Enum.filter(fn preview ->
      case Map.get(latest_runs, preview.migration_timestamp) do
        nil -> true
        %Run{id: run_id} -> preview.id > run_id
      end
    end)
    |> Map.new(&{&1.migration_timestamp, &1})
  end

  defp mark_startable(migrations) do
    Enum.map(migrations, fn migration ->
      deps_satisfied = Enum.all?(migration.dependencies, &dependency_satisfied?/1)

      startable =
        is_nil(migration.broken) && !migration_active?(migration) && !Dependencies.applied?(migration) &&
          !migration.skipped &&
          deps_satisfied

      Map.put(migration, :startable, startable)
    end)
  end

  defp migration_active?(%{latest_run: %Run{status: status}}), do: status in [:running, :pending]
  defp migration_active?(_migration), do: false

  defp dependency_satisfied?(%{known: false}), do: false
  defp dependency_satisfied?(%{applied: applied}), do: applied
  defp dependency_satisfied?(%{status: :skipped}), do: true
  defp dependency_satisfied?(_dependency), do: false

  defp repo, do: Config.repo()
end
