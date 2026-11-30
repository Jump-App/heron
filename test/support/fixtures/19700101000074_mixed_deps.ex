defmodule Heron.Test.Fixtures.MixedDeps do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration with an unknown and an invalid dependency",
    dependencies: [Heron.Test.Fixtures.DoesNotExist, 42],
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", where: false, select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
