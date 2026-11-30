defmodule Heron.Test.Fixtures.HangingBatch do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose batch tells the process registered in its metadata, then hangs",
    batch_size: 1,
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", where: r.migration_name == "hanging_record", select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(_records, %{metadata: %{"notify" => name}}) do
    send(String.to_existing_atom(name), {:batch_started, self()})
    Process.sleep(:infinity)
  end
end
