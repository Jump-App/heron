defmodule Heron.Test.Fixtures.BrokenWindow do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose start window raises when checked",
    start_window: :broken,
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", where: false, select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
