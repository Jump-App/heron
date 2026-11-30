defmodule Heron.Test.Fixtures.StopDuringBatchErrorReturn do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that stops its own run mid-batch, then returns an error instead of raising",
    batch_size: 1,
    throttle_ms: 1

  alias Heron.Migration

  @impl Migration
  def query(_run) do
    from(r in "heron_runs", select: %{id: r.id})
  end

  @impl Migration
  def migrate_batch(_records, run) do
    {:ok, _stopped} = Heron.stop_run(run)
    {:error, :query_canceled}
  end
end
