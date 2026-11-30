defmodule Heron.Test.Fixtures.Batch do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that selects test records one at a time",
    batch_size: 1,
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run) do
    from(r in "heron_runs",
      where: r.migration_name == "batch_test_record",
      select: %{id: r.id}
    )
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
