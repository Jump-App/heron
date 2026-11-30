defmodule Heron.Test.Fixtures.UuidIds do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration over a table with uuid ids, selected without a schema",
    batch_size: 1,
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_uuid_records", select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(records, _run) do
    ids = Enum.map(records, & &1.id)
    Heron.TestRepo.update_all(from(r in "heron_uuid_records", where: r.id in ^ids), inc: [visits: 1])
    :ok
  end
end
