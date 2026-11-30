defmodule Heron.Test.Fixtures.DepSkippedParent do
  @moduledoc false

  use Heron.Migration,
    description: "Depends on Skippable (a skip? == true migration)",
    dependencies: [Heron.Test.Fixtures.Skippable],
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run) do
    from(u in "heron_runs", where: false, select: %{id: u.id})
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
