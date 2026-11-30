defmodule Heron.Test.Fixtures.EarlierChild do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose dependency has a later timestamp",
    dependencies: [Heron.Test.Fixtures.LaterParent],
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", where: false, select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
