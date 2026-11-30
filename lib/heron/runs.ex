defmodule Heron.Runs do
  @moduledoc false

  import Ecto.Query

  alias Heron.Config
  alias Heron.Dependencies
  alias Heron.Registry
  alias Heron.Run
  alias Heron.Util

  @spec get_run(term()) :: Run.t() | nil
  def get_run(nil), do: nil

  def get_run(id) do
    case Ecto.Type.cast(:id, id) do
      {:ok, id} -> repo().get(Run, id)
      :error -> nil
    end
  end

  @doc "The run matching `attrs`, a keyword list or map of `Heron.Run` fields, or `nil`."
  def get_run_by(attrs), do: repo().get_by(Run, attrs)

  @spec list_runs(map()) :: [Run.t()]
  def list_runs(filters \\ %{}) do
    Run
    |> apply_run_filters(filters)
    |> order_by([r], desc: r.id)
    |> repo().all()
  end

  @doc """
  Inserts a run with `attrs`, without the checks `begin_migration/2` makes. Useful for setting up
  runs in tests.
  """
  def create_run(attrs) do
    %Run{}
    |> Run.changeset(attrs)
    |> repo().insert()
  end

  @doc """
  Updates `run` with `attrs`, whoever owns it. Code working on a run uses `update_active_run/2`,
  which only writes while it still owns the run.
  """
  def update_run(%Run{} = run, attrs) do
    run
    |> Run.changeset(attrs)
    |> repo().update()
  end

  def lock_run(id) do
    case Ecto.Type.cast(:id, id) do
      {:ok, id} -> repo().one(from(r in Run, where: r.id == ^id, lock: "FOR UPDATE"))
      :error -> nil
    end
  end

  def latest_run_for_timestamp(timestamp) do
    from(r in Run,
      where: r.migration_timestamp == ^timestamp and r.status != :preview_failed,
      order_by: [desc: r.id],
      limit: 1
    )
    |> repo().one()
  end

  @doc "Records a message against `run` through the configured `Heron.RunLog`."
  @spec log(Run.t(), Heron.RunLog.level(), String.t()) :: any()
  def log(%Run{} = run, level, message) when level in [:info, :warning, :error] do
    Config.run_log().log(run, level, message)
  end

  @spec list_log_entries(Run.t(), pos_integer()) :: [Heron.RunLog.entry()]
  def list_log_entries(%Run{} = run, limit \\ 100), do: Config.run_log().list(run, limit)

  @doc "The registered migration module `run` belongs to, or `nil`."
  @spec migration_for(Run.t()) :: module() | nil
  def migration_for(%Run{migration_timestamp: timestamp}) do
    case Registry.get_by_timestamp(timestamp) do
      {module, _ts} -> module
      nil -> nil
    end
  end

  @doc """
  Whether `module` is applied: its latest run completed forward, or it is skipped.
  """
  @spec completed?(module()) :: boolean()
  def completed?(module) do
    Dependencies.applied?(%{
      skipped: Util.callback?(module, :skip?),
      latest_run: latest_run_for_timestamp(module.__migration_timestamp__())
    })
  end

  def direction_query(module, %Run{direction: :reverse} = run), do: module.reverse_query(run)
  def direction_query(module, run), do: module.query(run)

  @doc """
  Whether `run` may still begin or continue work.
  """
  @spec active?(Run.t()) :: boolean()
  def active?(%Run{id: id}) do
    from(r in Run, where: r.id == ^id and r.status in [:pending, :running])
    |> repo().exists?()
  end

  @doc "Whether any run is `:running`."
  def any_running? do
    from(r in Run, where: r.status == :running)
    |> repo().exists?()
  end

  @doc """
  Whether any migration run is currently active — `:running` or `:pending`
  (enqueued/finalizing but not yet processing batches). Automatic starts wait
  until no run is active.
  """
  def any_active? do
    from(r in Run, where: r.status in [:running, :pending])
    |> repo().exists?()
  end

  def latest_runs_for_timestamps([]), do: %{}

  def latest_runs_for_timestamps(timestamps) do
    from(r in Run,
      where: r.migration_timestamp in ^timestamps and r.status != :preview_failed,
      distinct: r.migration_timestamp,
      order_by: [asc: r.migration_timestamp, desc: r.id]
    )
    |> repo().all()
    |> Map.new(&{&1.migration_timestamp, &1})
  end

  defp apply_run_filters(query, filters) do
    Enum.reduce(filters, query, fn
      {:status, status}, q -> where(q, [r], r.status == ^status)
      {:migration_timestamp, ts}, q -> where(q, [r], r.migration_timestamp == ^ts)
      {:limit, count}, q -> limit(q, ^count)
    end)
  end

  defp repo, do: Config.repo()
end
