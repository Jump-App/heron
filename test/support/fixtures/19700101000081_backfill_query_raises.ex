defmodule Heron.Test.Fixtures.BackfillQueryRaises do
  @moduledoc false

  use Heron.Migration,
    description: "Test backfill whose query raises while counting",
    strategy: :backfill,
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: raise(ArgumentError, "count exploded")

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
