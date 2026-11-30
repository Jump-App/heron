defmodule Heron.Jobs.MissingModuleTest do
  use Heron.DataCase, async: true

  alias Heron.Jobs.FinalizeRun
  alias Heron.Jobs.RunMigration

  defp run_of_unknown_migration(status) do
    create(Heron.Run, migration_name: "NotDeployedHere", migration_timestamp: "29991231000000", status: status)
  end

  test "a batch job for a migration this node doesn't have waits for one that does" do
    run = run_of_unknown_migration(:running)

    assert {:snooze, _seconds} = perform_job(RunMigration, %{run_id: run.id})
    assert %Heron.Run{status: :running} = Heron.get_run(run.id)
  end

  test "a finalize job for a migration this node doesn't have waits for one that does" do
    run = run_of_unknown_migration(:pending)

    assert {:snooze, _seconds} = perform_job(FinalizeRun, %{run_id: run.id})
    assert %Heron.Run{status: :pending} = Heron.get_run(run.id)
  end

  test "gives up an hour after the job was first enqueued, without failing the run" do
    run = run_of_unknown_migration(:running)
    {:ok, job} = Oban.insert(RunMigration.new(%{run_id: run.id}))
    two_hours_ago = DateTime.add(DateTime.utc_now(), -7200)
    Repo.update_all(from(j in Oban.Job, where: j.id == ^job.id), set: [inserted_at: two_hours_ago])

    assert {:cancel, _reason} = RunMigration.perform(Repo.get!(Oban.Job, job.id))
    assert %Heron.Run{status: :running} = Heron.get_run(run.id)
  end

  test "keeps waiting while the job is younger than an hour" do
    run = run_of_unknown_migration(:running)
    {:ok, job} = Oban.insert(RunMigration.new(%{run_id: run.id}))

    assert {:snooze, _seconds} = RunMigration.perform(Repo.get!(Oban.Job, job.id))
  end
end
