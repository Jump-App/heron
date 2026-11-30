defmodule Heron.Test.Fixtures.StopsItself do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that stops its own run where its metadata says, and reports its callbacks",
    batch_size: 1,
    batches_to_verify: 1,
    pre_start_count?: false,
    throttle_ms: 1

  @impl Heron.Migration
  def query(run) do
    stop_if(run, "query")
    from(r in "heron_runs", where: r.migration_name == "stops_itself_record", select: %{id: r.id})
  end

  @impl Heron.Migration
  def migrate_batch(records, run) do
    send(self(), {:migrated, records})
    stop_if(run, "batch")
    :ok
  end

  @impl Heron.Migration
  def verify(_records) do
    send(self(), :verified)
    :ok
  end

  defp stop_if(%{metadata: %{"stop_in" => stage}} = run, stage), do: Heron.stop_run(run)
  defp stop_if(_run, _stage), do: :ok
end
