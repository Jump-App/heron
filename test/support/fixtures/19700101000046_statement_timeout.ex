defmodule Heron.Test.Fixtures.StatementTimeout do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose transactional batch outlives query_timeout_ms",
    batch_size: 1,
    query_timeout_ms: 100,
    batch_transaction?: true,
    throttle_ms: 1

  alias Heron.Migration
  alias Heron.TestRepo, as: Repo

  @impl Migration
  def query(_run) do
    from(r in "heron_runs",
      where: r.migration_name == "statement_timeout_test_record",
      select: %{id: r.id}
    )
  end

  @impl Migration
  def migrate_batch(_records, run) do
    {:ok, _entry} = Heron.log(run, :info, "inside batch")
    Repo.query!("SELECT pg_sleep(1)")
    :ok
  end
end
