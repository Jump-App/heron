defmodule Heron.Test.Fixtures.Crashing do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose batch raises",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run) do
    from(r in "heron_runs", where: r.migration_name == "crashing_test_record", select: %{id: r.id})
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: raise(ArgumentError, "bad record")
end
