defmodule Heron.Test.Fixtures.RunawayBackfill do
  @moduledoc false

  use Heron.Migration,
    description: "Test backfill migration that never consumes the records it processes",
    strategy: :backfill,
    batch_size: 1,
    max_records_factor: 2,
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run) do
    from(r in "heron_runs",
      where: r.migration_name == "Runaway Example",
      select: %{id: r.id}
    )
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok

  @impl Heron.Migration
  def reverse_query(run), do: query(run)

  @impl Heron.Migration
  def reverse_batch(_records, _run), do: :ok
end
