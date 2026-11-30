defmodule Heron.Test.Fixtures.MissingTableBackfill do
  @moduledoc false

  use Heron.Migration,
    description: "Test backfill whose query reads a table that doesn't exist",
    strategy: :backfill,
    batch_size: 1,
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_missing_table", select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
