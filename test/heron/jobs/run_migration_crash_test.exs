defmodule Heron.Jobs.RunMigrationCrashTest do
  use Heron.DataCase, async: true

  alias Heron.Jobs.RunMigration
  alias Heron.Test.Fixtures.BadBatch

  defp start(how) do
    create(Heron.Run, migration_name: "bad_batch_record", migration_timestamp: "19990101000000", status: :completed)
    {:ok, run} = Heron.begin_migration(BadBatch, metadata: %{"how" => how})
    run
  end

  defp assert_failed(run) do
    assert %Heron.Run{status: :failed, error_message: "Job crashed: " <> _} = Heron.get_run(run.id)

    stale = DateTime.add(DateTime.utc_now(), -3600)
    Repo.update_all(from(r in Heron.Run, where: r.id == ^run.id), set: [updated_at: stale])
    assert Heron.list_orphaned_running_runs(600) == []
  end

  test "a batch that throws fails the run and still fails the job" do
    run = start("throw")

    assert_raise Oban.CrashError, ~r/throw/, fn -> perform_job(RunMigration, %{run_id: run.id}) end
    assert_failed(run)
  end

  test "a batch that exits fails the run and still fails the job" do
    run = start("exit")

    assert_raise Oban.CrashError, ~r/exit/, fn -> perform_job(RunMigration, %{run_id: run.id}) end
    assert_failed(run)
  end
end
