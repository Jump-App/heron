defmodule Heron.Test.Fixtures.Owned do
  @moduledoc false

  use Heron.Test.OwnedMigration,
    owner: "someone",
    description: "Test migration defined through a wrapper macro",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", where: false, select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
