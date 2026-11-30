defmodule Heron.Test.Fixtures.ChildOfFailing do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that depends on a migration that fails",
    dependencies: [Heron.Test.Fixtures.Failing],
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", where: false, select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
