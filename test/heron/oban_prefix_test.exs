defmodule Heron.ObanPrefixTest do
  # Points Heron at an Oban instance whose tables live in another schema.
  use Heron.DataCase, async: false

  alias Heron.Jobs.RunMigration
  alias Heron.Test.Migrations.Example

  setup do
    start_supervised!({Oban, name: Heron.PrefixedOban, repo: Heron.TestRepo, prefix: "heron_oban", testing: :manual})
    put_heron_env(:oban, Heron.PrefixedOban)
    :ok
  end

  defp stale_running_run do
    run =
      create(Heron.Run,
        migration_name: "Example",
        migration_timestamp: Example.__migration_timestamp__(),
        status: :running
      )

    stale = DateTime.add(DateTime.utc_now(), -3600)
    Repo.update_all(from(r in Heron.Run, where: r.id == ^run.id), set: [updated_at: stale])
    run
  end

  test "a job in the configured Oban schema keeps its run from being orphaned" do
    run = stale_running_run()
    {:ok, _job} = Oban.insert(Heron.PrefixedOban, RunMigration.new(%{run_id: run.id}))

    assert Heron.list_orphaned_running_runs(600) == []
  end

  test "a job in another Oban schema doesn't count" do
    run = stale_running_run()
    {:ok, _job} = Oban.insert(Oban, RunMigration.new(%{run_id: run.id}))

    assert [%Heron.Run{id: id}] = Heron.list_orphaned_running_runs(600)
    assert id == run.id
  end
end
