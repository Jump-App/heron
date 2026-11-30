defmodule Heron.Test.Fixtures.Recording do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that tells its own process when its callbacks run",
    batch_size: 1,
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", where: r.migration_name == "recording_record", select: %{id: r.id})

  @impl Heron.Migration
  def before_run(_run) do
    send(self(), :before_run)
    :ok
  end

  @impl Heron.Migration
  def migrate_batch(records, _run) do
    send(self(), {:migrated, records})
    :ok
  end
end
