defmodule Heron.Test.Fixtures.DepUnknown do
  @moduledoc false

  use Heron.Migration,
    description: "Depends on a module that is not registered",
    throttle_ms: 1

  alias Heron.Migration

  @impl Migration
  def dependencies, do: [Heron.Test.Fixtures.NotARealMigration]

  @impl Migration
  def query(_run) do
    from(u in "heron_runs", where: false, select: %{id: u.id})
  end

  @impl Migration
  def migrate_batch(_records, _run), do: :ok
end
