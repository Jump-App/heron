defmodule Heron.Test.Fixtures.CountsBothWays do
  @moduledoc false

  use Heron.Migration,
    description: "Test cursor migration with separate forward and reverse counts",
    batch_size: 1,
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", where: false, select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok

  @impl Heron.Migration
  def reverse_query(run), do: query(run)

  @impl Heron.Migration
  def reverse_batch(_records, _run), do: :ok

  @impl Heron.Migration
  def total_count, do: 100

  @impl Heron.Migration
  def reverse_total_count, do: 2
end
