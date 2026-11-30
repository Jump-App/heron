defmodule Heron.Test.Fixtures.VerifyFailing do
  @moduledoc false

  use Heron.Migration,
    description: "Test transactional migration whose verification fails",
    batch_size: 1,
    batch_transaction?: true,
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
  def verify(records), do: {:error, {:verification_mismatch, records}}
end
