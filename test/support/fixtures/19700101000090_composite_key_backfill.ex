defmodule Heron.Test.Fixtures.CompositeKeyBackfill do
  @moduledoc false

  use Heron.Migration,
    description: "Test backfill whose rows have a composite key and no id",
    strategy: :backfill,
    batch_size: 2,
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run) do
    from(r in "heron_keyed_records", where: not r.done, select: %{account_id: r.account_id, key: r.key})
  end

  @impl Heron.Migration
  def migrate_batch(records, _run) do
    Enum.each(records, fn %{account_id: account_id, key: key} ->
      Heron.TestRepo.update_all(
        from(r in "heron_keyed_records", where: r.account_id == ^account_id and r.key == ^key),
        set: [done: true]
      )
    end)
  end
end
