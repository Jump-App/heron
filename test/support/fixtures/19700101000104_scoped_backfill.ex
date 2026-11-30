defmodule Heron.Test.Fixtures.ScopedBackfill do
  @moduledoc false

  use Heron.Migration,
    description: "Test backfill whose query needs the scope its before_run/1 stores",
    strategy: :backfill,
    batch_size: 1,
    throttle_ms: 1

  @impl Heron.Migration
  def query(%{metadata: %{"scope" => _scope}}), do: from(r in "heron_runs", where: false, select: %{id: r.id})
  def query(_run), do: raise("query/1 ran before before_run/1 stored its scope")

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok

  @impl Heron.Migration
  def before_run(run) do
    Heron.TestRepo.update_all(from(r in Heron.Run, where: r.id == ^run.id),
      set: [metadata: %{"scope" => "initialized"}]
    )

    :ok
  end
end
