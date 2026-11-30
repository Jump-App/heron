defmodule Heron.Test.Fixtures.Consuming do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that deletes the records it processes",
    batch_size: 1,
    throttle_ms: 1

  import Ecto.Query

  alias Heron.TestRepo, as: Repo

  @impl Heron.Migration
  def query(_run) do
    from(r in "heron_runs",
      where: r.migration_name == "consuming_test_record",
      select: %{id: r.id}
    )
  end

  @impl Heron.Migration
  def migrate_batch(records, _run) do
    ids = Enum.map(records, & &1.id)

    from(r in "heron_runs", where: r.id in ^ids)
    |> Repo.delete_all()

    :ok
  end
end
