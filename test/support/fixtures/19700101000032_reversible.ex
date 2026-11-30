defmodule Heron.Test.Fixtures.Reversible do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that can be reverted",
    batch_size: 1,
    throttle_ms: 1

  alias Heron.TestRepo, as: Repo

  defmodule Record do
    use Ecto.Schema

    @primary_key {:id, :integer, autogenerate: false}
    schema "datamigration_reversible_records" do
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
end
