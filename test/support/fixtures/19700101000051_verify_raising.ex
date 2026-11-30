defmodule Heron.Test.Fixtures.VerifyRaising do
  @moduledoc false

  use Heron.Migration,
    description: "Test non-transactional migration whose verification raises",
    batch_size: 1,
    batches_to_verify: 1,
    throttle_ms: 1

  alias Heron.Test.Fixtures.Verifying.Record
  alias Heron.TestRepo, as: Repo

  @impl Heron.Migration
  def query(_run) do
    from(r in Record, where: r.processed == false, select: %{id: r.id})
  end

  @impl Heron.Migration
  def migrate_batch(records, _run) do
    ids = Enum.map(records, & &1.id)

    from(r in Record, where: r.id in ^ids)
    |> Repo.update_all(set: [processed: true])

    :ok
  end

  @impl Heron.Migration
  def verify(_records), do: raise("verification crashed")
end
