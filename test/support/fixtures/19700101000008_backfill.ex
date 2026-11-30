defmodule Heron.Test.Fixtures.Backfill do
  @moduledoc false

  use Heron.Migration,
    description: "Test backfill migration that updates records it processes",
    strategy: :backfill,
    batch_size: 1,
    throttle_ms: 1

  alias Heron.TestRepo, as: Repo

  @impl Heron.Migration
  def query(_run) do
    from(r in "heron_runs",
      where: r.migration_name == "Backfill Example" and is_nil(r.cursor),
      select: %{id: r.id}
    )
  end

  @impl Heron.Migration
  def migrate_batch(records, _run) do
    ids = Enum.map(records, & &1.id)

    from(r in "heron_runs", where: r.id in ^ids)
    |> Repo.update_all(set: [cursor: "backfilled"])

    :ok
  end
end
