defmodule Heron.Test.Fixtures.ReversibleParent do
  @moduledoc false

  use Heron.Migration,
    description: "Reversible migration with a dependent",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(u in "heron_runs", where: false, select: %{id: u.id})

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok

  @impl Heron.Migration
  def reverse_query(_run), do: from(u in "heron_runs", where: false, select: %{id: u.id})

  @impl Heron.Migration
  def reverse_batch(_records, _run), do: :ok
end
