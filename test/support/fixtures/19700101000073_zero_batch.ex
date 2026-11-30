defmodule Heron.Test.Fixtures.ZeroBatch do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose batch_size callback returns zero",
    throttle_ms: 1

  @impl Heron.Migration
  def batch_size, do: 0

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
