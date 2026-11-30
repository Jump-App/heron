defmodule Heron.Dependencies do
  @moduledoc false

  import Ecto.Query

  alias Heron.Config
  alias Heron.Migration
  alias Heron.Registry
  alias Heron.Run
  alias Heron.Runs
  alias Heron.Util

  def dependency_timestamps(module), do: module |> declared_dependencies() |> Enum.map(& &1.__migration_timestamp__())

  def check_dependency_graph(module, :forward, _opts), do: check_dependencies_completed(module)

  def check_dependency_graph(module, :reverse, opts),
    do: check_dependents_reverted(module, Keyword.get(opts, :allow_irreversible_dependents, false))

  defp check_dependents_reverted(module, allow_irreversible?) do
    case dependents_of(module) do
      {dependents, []} -> check_reverted(module, dependents, allow_irreversible?)
      {_dependents, unreadable} -> {:error, {:dependencies_unreadable, Enum.map(unreadable, &Util.short_name/1)}}
    end
  end

  defp check_reverted(module, dependents, allow_irreversible?) do
    {known, unknown} = recorded_dependents(module)
    dependents = Enum.uniq(dependents ++ known)
    latest_runs = Runs.latest_runs_for_timestamps(Enum.map(dependents, & &1.__migration_timestamp__()) ++ unknown)

    states =
      Enum.map(dependents, fn dependent ->
        {Util.short_name(dependent),
         dependent_state(dependent, Map.get(latest_runs, dependent.__migration_timestamp__()))}
      end) ++
        Enum.map(unknown, fn timestamp ->
          run = Map.get(latest_runs, timestamp)
          {run && run.migration_name, unknown_dependent_state(run)}
        end)

    case {names_in(states, :not_reverted), names_in(states, :irreversible)} do
      {[], []} -> :ok
      {[], _irreversible} when allow_irreversible? -> :ok
      {[], irreversible} -> {:error, {:dependents_not_reversible, irreversible}}
      {not_reverted, _irreversible} -> {:error, {:dependents_not_reverted, not_reverted}}
    end
  end

  defp names_in(states, state), do: for({name, ^state} <- states, do: name)

  # Migrations whose forward runs recorded `module` as a dependency, split into the modules this node
  # has registered and the timestamps it doesn't know.
  defp recorded_dependents(module) do
    timestamp = module.__migration_timestamp__()

    from(r in Run,
      where: r.direction == :forward and r.status != :preview_failed and ^timestamp in r.dependency_timestamps,
      distinct: true,
      select: r.migration_timestamp
    )
    |> repo().all()
    |> Enum.reduce({[], []}, fn dependent, {known, unknown} ->
      case Registry.get_by_timestamp(dependent) do
        {dependent_module, _ts} -> {[dependent_module | known], unknown}
        nil -> {known, [dependent | unknown]}
      end
    end)
  end

  # A dependent that's working blocks a revert whatever it is. One applied, even partly, blocks it
  # until it's reverted, or, if it can't be, until the revert is explicitly allowed to go ahead
  # underneath it.
  defp dependent_state(dependent, latest_run) do
    cond do
      match?(%Run{status: status} when status in [:pending, :running], latest_run) -> :not_reverted
      Util.exported?(dependent, :skip?, 0) and dependent.skip?() -> :reverted
      is_nil(latest_run) -> :reverted
      match?(%Run{status: :completed, direction: :reverse}, latest_run) -> :reverted
      not Migration.reversible?(dependent) -> :irreversible
      true -> :not_reverted
    end
  end

  defp unknown_dependent_state(nil), do: :reverted
  defp unknown_dependent_state(%Run{status: :completed, direction: :reverse}), do: :reverted
  defp unknown_dependent_state(%Run{}), do: :not_reverted

  # Reads the declarations as written, so a migration that names `module` counts as its dependent
  # even when its other entries are unknown or invalid, or it returned a bare module.
  # Also returns the migrations whose dependencies can't be read, since any of them might depend on
  # `module`.
  defp dependents_of(module) do
    Registry.list()
    |> Enum.reject(fn {other, _ts} -> other == module end)
    |> Enum.reduce({[], []}, fn {other, _ts}, {dependents, unreadable} ->
      case read_dependencies(other) do
        {:ok, deps} ->
          if(module in List.wrap(deps), do: {[other | dependents], unreadable}, else: {dependents, unreadable})

        {:error, {:unreadable_dependencies, _message}} ->
          {dependents, [other | unreadable]}
      end
    end)
    |> then(fn {dependents, unreadable} -> {Enum.reverse(dependents), Enum.reverse(unreadable)} end)
  end

  defp declared_dependencies(module) do
    case dependencies_for(module) do
      {:ok, deps} -> deps
      {:error, _reason} -> []
    end
  end

  defp check_dependencies_completed(module) do
    with {:ok, deps} <- dependencies_for(module) do
      latest_runs =
        deps
        |> Enum.map(& &1.__migration_timestamp__())
        |> Runs.latest_runs_for_timestamps()

      unsatisfied =
        Enum.reject(deps, fn dep ->
          skipped = Util.exported?(dep, :skip?, 0) and dep.skip?()
          skipped or dependency_applied?(dep, Map.get(latest_runs, dep.__migration_timestamp__()))
        end)

      if unsatisfied == [] do
        :ok
      else
        {:error, {:dependencies_incomplete, Enum.map(unsatisfied, &Util.short_name/1)}}
      end
    end
  end

  # A dependency whose own skip?/0 raises is listed as broken, and doesn't count as skipped here.
  def skipped_dependency?(dep) do
    Util.callback?(dep, :skip?)
  rescue
    _exception -> false
  catch
    kind, _reason when kind in [:exit, :throw] -> false
  end

  def dependency_applied?(module, run) do
    applied?(%{module: module, skipped: false, latest_run: run})
  end

  def dependencies_for(module) do
    with {:ok, deps} <- read_dependencies(module) do
      validate_dependencies(module, deps)
    end
  end

  defp read_dependencies(module) do
    if Util.exported?(module, :dependencies, 0), do: {:ok, module.dependencies()}, else: {:ok, []}
  rescue
    exception -> {:error, {:unreadable_dependencies, Exception.message(exception)}}
  catch
    kind, reason when kind in [:exit, :throw] -> {:error, {:unreadable_dependencies, "#{kind}: #{inspect(reason)}"}}
  end

  @doc """
  Whether a migration is *applied* — the single "is this migration done?" read model, shared by
  `list_migrations/0`, the dashboard's Completed/Incomplete filter and the mix tasks.

  A migration is applied when its latest run is `completed + forward`. A skipped migration
  also counts as applied. A reverted run (`completed + reverse`) is NOT applied.
  """
  @spec applied?(map()) :: boolean()
  def applied?(%{skipped: true}), do: true
  def applied?(migration), do: applied_forward?(migration.latest_run)

  defp applied_forward?(%Run{status: :completed, direction: :forward}), do: true
  defp applied_forward?(_run), do: false

  defp validate_dependencies(_module, deps) when is_list(deps) do
    deps
    |> Enum.reduce({[], [], []}, fn dep, {valid, unknown, invalid} ->
      case validate_dependency_entry(dep) do
        {:ok, dependency_module} ->
          {[dependency_module | valid], unknown, invalid}

        {:unknown, name} ->
          {valid, [name | unknown], invalid}

        {:invalid, message} ->
          {valid, unknown, [message | invalid]}
      end
    end)
    |> case do
      {_valid, unknown_names, invalid_messages} when invalid_messages != [] ->
        unknown_messages = Enum.map(unknown_names, &"#{&1} is not a known module")
        {:error, {:invalid_dependencies, Enum.reverse(invalid_messages) ++ Enum.reverse(unknown_messages)}}

      {_valid, unknown_names, []} when unknown_names != [] ->
        {:error, {:unknown_dependencies, Enum.reverse(unknown_names)}}

      {valid, [], []} ->
        {:ok, Enum.reverse(valid)}
    end
  end

  defp validate_dependencies(module, other) do
    {:error,
     {:invalid_dependencies,
      [
        "#{inspect(module)}.dependencies/0 must return a list, got: #{inspect(other)}"
      ]}}
  end

  defp validate_dependency_entry(dep) when not is_atom(dep) do
    {:invalid, "Dependency #{inspect(dep)} must be a module atom"}
  end

  defp validate_dependency_entry(dep) do
    case Code.ensure_compiled(dep) do
      {:module, _} ->
        if Registry.migration?(dep),
          do: {:ok, dep},
          else: {:invalid, "#{inspect(dep)} is not a registered Heron migration"}

      {:error, _reason} ->
        {:unknown, Util.short_name(dep)}
    end
  end

  def dependency_placeholder(name_or_module, reason) do
    %{
      module: if(is_atom(name_or_module), do: name_or_module),
      name: if(is_atom(name_or_module), do: Util.short_name(name_or_module), else: name_or_module),
      timestamp: nil,
      status: nil,
      known: false,
      reason: reason
    }
  end

  defp repo, do: Config.repo()
end
