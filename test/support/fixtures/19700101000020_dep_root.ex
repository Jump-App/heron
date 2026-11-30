defmodule Heron.Test.Fixtures.DepRoot do
  @moduledoc false

  use Heron.Migration,
    description: "Root of a dependency chain (no dependencies)",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run) do
    from(u in "heron_runs", where: false, select: %{id: u.id})
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
