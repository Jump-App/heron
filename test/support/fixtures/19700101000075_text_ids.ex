defmodule Heron.Test.Fixtures.TextIds do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration over a table with numeric-looking text ids",
    batch_size: 1,
    throttle_ms: 1

  alias Heron.TestRepo, as: Repo

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_text_id_records", where: not r.processed, select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(records, _run) do
    ids = Enum.map(records, & &1.id)
    Repo.update_all(from(r in "heron_text_id_records", where: r.id in ^ids), set: [processed: true])
    :ok
  end
end
