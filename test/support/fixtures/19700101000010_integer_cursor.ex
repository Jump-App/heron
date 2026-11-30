defmodule Heron.Test.Fixtures.IntegerCursor do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that uses an integer cursor",
    batch_size: 1,
    throttle_ms: 1

  defmodule Record do
    use Ecto.Schema

    @primary_key {:id, :integer, autogenerate: false}
    schema "datamigration_integer_cursor_records" do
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
    |> Heron.TestRepo.update_all(set: [processed: true])

    :ok
  end
end
