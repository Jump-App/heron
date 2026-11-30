defmodule Heron.Test.Fixtures.LongThrottle do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that waits five seconds between batches",
    batch_size: 1,
    throttle_ms: 5_000

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", where: r.migration_name == "long_throttle_record", select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
