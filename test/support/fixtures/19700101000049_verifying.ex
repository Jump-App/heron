defmodule Heron.Test.Fixtures.Verifying do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that verifies its first two batches",
    batch_size: 1,
    batches_to_verify: 2,
    throttle_ms: 1

  alias Heron.TestRepo, as: Repo

  defmodule Record do
    use Ecto.Schema

    @primary_key {:id, :integer, autogenerate: false}
    schema "datamigration_verify_records" do
      field :processed, :boolean, default: false
    end
  end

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
  def reverse_query(_run) do
    from(r in Record, where: r.processed == true, select: %{id: r.id})
  end

  @impl Heron.Migration
  def reverse_batch(records, _run) do
    ids = Enum.map(records, & &1.id)

    from(r in Record, where: r.id in ^ids)
    |> Repo.update_all(set: [processed: false])

    :ok
  end

  @impl Heron.Migration
  def verify(records) do
    send(self(), {:verified, records})
    ids = Enum.map(records, & &1.id)

    case Repo.all(from(r in Record, where: r.id in ^ids and r.processed == false, select: r.id)) do
      [] -> :ok
      unprocessed -> {:error, {:not_processed, unprocessed}}
    end
  end
end
