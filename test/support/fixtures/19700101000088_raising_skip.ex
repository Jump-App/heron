defmodule Heron.Test.Fixtures.RaisingSkip do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose skip check raises",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", where: false, select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok

  @impl Heron.Migration
  def skip?, do: raise("skip check exploded")
end
