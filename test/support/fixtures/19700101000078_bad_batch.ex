defmodule Heron.Test.Fixtures.BadBatch do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose batch throws or exits, as its run's metadata says",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", where: r.migration_name == "bad_batch_record", select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(_records, run) do
    case run.metadata["how"] do
      "throw" -> throw(:bad_batch)
      "exit" -> exit(:bad_batch)
    end
  end
end
