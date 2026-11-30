defmodule Heron.Test.Fixtures.RunawayUnbounded do
  @moduledoc false

  use Heron.Migration,
    description: "Test backfill migration that never consumes its records and opts out of the runaway check",
    strategy: :backfill,
    batch_size: 1,
    max_records_factor: nil,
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
end
