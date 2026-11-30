defmodule Heron.Test.Fixtures.DryRunWithoutCount do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that skips preview count",
    throttle_ms: 1

  alias Heron.Migration

  @impl Migration
  def query(_run) do
    from(r in "heron_runs",
      where: r.migration_name == "batch_test_record",
      select: %{id: r.id}
    )
  end

  @impl Migration
  def dry_run_total_count(_run), do: nil

  @impl Migration
  def migrate_batch(_records, _run), do: :ok
end
