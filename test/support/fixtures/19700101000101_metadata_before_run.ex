defmodule Heron.Test.Fixtures.MetadataBeforeRun do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose before_run/1 stores metadata the batches read",
    batch_size: 1,
    throttle_ms: 1

  alias Heron.Migration

  @impl Migration
  def query(run) do
    send(self(), {:query_metadata, run.metadata})
    from(r in "heron_runs", where: false, select: %{id: r.id})
  end

  @impl Migration
  def migrate_batch(_records, _run), do: :ok

  @impl Migration
  def before_run(run) do
    Heron.TestRepo.update_all(from(r in Heron.Run, where: r.id == ^run.id),
      set: [metadata: %{"scope" => "initialized"}]
    )

    :ok
  end
end
