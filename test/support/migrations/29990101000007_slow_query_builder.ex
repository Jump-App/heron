defmodule Heron.Test.Migrations.SlowQueryBuilder do
  @moduledoc false

  use Heron.Migration,
    description: "Queries the database while building its query",
    throttle_ms: 1

  alias Heron.TestRepo, as: Repo

  @impl Heron.Migration
  def query(_run) do
    Repo.query!("SELECT pg_sleep(0.3)")
    from(r in "heron_runs", where: false, select: %{id: r.id})
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
