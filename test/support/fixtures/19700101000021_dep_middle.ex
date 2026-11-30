defmodule Heron.Test.Fixtures.DepMiddle do
  @moduledoc false

  use Heron.Migration,
    description: "Depends on DepRoot",
    dependencies: [Heron.Test.Fixtures.DepRoot],
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run) do
    from(u in "heron_runs", where: false, select: %{id: u.id})
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
