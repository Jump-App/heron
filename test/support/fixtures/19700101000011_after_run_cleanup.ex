defmodule Heron.Test.Fixtures.AfterRunCleanup do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that cleans up its temp table after completion",
    throttle_ms: 1

  alias Heron.Migration
  alias Heron.TestRepo, as: Repo

  defmodule Record do
    use Ecto.Schema

    @primary_key {:id, :integer, autogenerate: false}
    schema "datamigration_after_run_cleanup_records" do
      field :processed, :boolean, default: false
    end
  end

  @impl Migration
  def query(_run) do
    from(r in Record, where: r.processed == false, select: %{id: r.id})
  end

  @impl Migration
  def migrate_batch(records, _run) do
    ids = Enum.map(records, & &1.id)

    from(r in Record, where: r.id in ^ids)
    |> Repo.update_all(set: [processed: true])

    :ok
  end

  @impl Migration
  def after_run(_run) do
    Repo.query!("DROP TABLE IF EXISTS datamigration_after_run_cleanup_records")
    :ok
  end
end
