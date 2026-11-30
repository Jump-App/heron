defmodule Heron.Test.Fixtures.NonReversibleChild do
  @moduledoc false

  use Heron.Migration,
    description: "Non-reversible dependent of ReversibleParent",
    dependencies: [Heron.Test.Fixtures.ReversibleParent],
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(u in "heron_runs", where: false, select: %{id: u.id})

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
