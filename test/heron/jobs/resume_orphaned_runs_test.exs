defmodule Heron.Jobs.ResumeOrphanedRunsTest do
  use Heron.DataCase, async: true

  alias Heron.Jobs.FinalizeRun
  alias Heron.Jobs.ResumeOrphanedRuns
  alias Heron.Jobs.RunMigration
  alias Heron.Ownership
  alias Heron.Run, as: MigrationRun
  alias Heron.Test.Fixtures, as: TestMigrations

  @stale_seconds 600

  defp stale_run(module, status, opts) do
    age = Keyword.get(opts, :age_seconds, @stale_seconds + 60)
    inserted = DateTime.add(DateTime.utc_now(), -age, :second)

    {:ok, run} =
      Heron.create_run(%{
        migration_name: module |> Module.split() |> List.last(),
        migration_timestamp: module.__migration_timestamp__(),
        status: status
      })

    # create_run stamps updated_at to now; force it old enough to be considered orphaned.
    {1, _} =
      from(r in MigrationRun, where: r.id == ^run.id)
      |> Repo.update_all(set: [updated_at: inserted, started_at: inserted])

    Heron.get_run(run.id)
  end

  defp running_run(module, opts \\ []), do: stale_run(module, :running, opts)
  defp pending_run(module, opts \\ []), do: stale_run(module, :pending, opts)

  describe "list_orphaned_running_runs/1" do
    test "returns a stale :running run with no active RunMigration job" do
      run = running_run(TestMigrations.Noop)

      assert [%MigrationRun{id: id}] = Heron.list_orphaned_running_runs(@stale_seconds)
      assert id == run.id
    end

    test "ignores a :running run that still has an active RunMigration job" do
      run = running_run(TestMigrations.Noop)

      {:ok, _job} =
        %{run_id: run.id}
        |> RunMigration.new()
        |> Oban.insert()

      assert Heron.list_orphaned_running_runs(@stale_seconds) == []
    end

    test "ignores a :running run whose RunMigration job is suspended" do
      run = running_run(TestMigrations.Noop)

      {:ok, job} =
        %{run_id: run.id}
        |> RunMigration.new()
        |> Oban.insert()

      {1, _} = from(j in Oban.Job, where: j.id == ^job.id) |> Repo.update_all(set: [state: "suspended"])

      assert Heron.list_orphaned_running_runs(@stale_seconds) == []
    end

    test "ignores a recently-updated :running run (within the staleness window)" do
      running_run(TestMigrations.Noop, age_seconds: 10)

      assert Heron.list_orphaned_running_runs(@stale_seconds) == []
    end

    test "ignores non-:running runs" do
      Heron.create_run(%{
        migration_name: "Noop",
        migration_timestamp: TestMigrations.Noop.__migration_timestamp__(),
        status: :completed
      })

      assert Heron.list_orphaned_running_runs(@stale_seconds) == []
    end
  end

  describe "list_orphaned_pending_runs/1" do
    test "returns a stale :pending run with no active finalize or run job" do
      run = pending_run(TestMigrations.Noop)

      assert [%MigrationRun{id: id}] = Heron.list_orphaned_pending_runs(@stale_seconds)
      assert id == run.id
    end

    test "returns a stale finalized :pending run with no active job" do
      run = pending_run(TestMigrations.Noop)

      {1, _} =
        from(r in MigrationRun, where: r.id == ^run.id)
        |> Repo.update_all(set: [finalized_at: DateTime.utc_now()])

      assert [%MigrationRun{id: id}] = Heron.list_orphaned_pending_runs(@stale_seconds)
      assert id == run.id
    end

    test "ignores a :pending run with an active FinalizeRun job" do
      run = pending_run(TestMigrations.Noop)

      {:ok, _job} =
        %{run_id: run.id}
        |> FinalizeRun.new()
        |> Oban.insert()

      assert Heron.list_orphaned_pending_runs(@stale_seconds) == []
    end

    test "ignores a :pending run with an active RunMigration job" do
      run = pending_run(TestMigrations.Noop)

      {:ok, _job} =
        %{run_id: run.id}
        |> RunMigration.new()
        |> Oban.insert()

      assert Heron.list_orphaned_pending_runs(@stale_seconds) == []
    end

    test "ignores a recently-updated :pending run" do
      pending_run(TestMigrations.Noop, age_seconds: 10)

      assert Heron.list_orphaned_pending_runs(@stale_seconds) == []
    end
  end

  describe "recover_run/1" do
    test "enqueues RunMigration for a batch-strategy migration" do
      run = running_run(TestMigrations.Noop)

      {:ok, _job} = Heron.recover_run(run)

      assert_enqueued(worker: RunMigration, args: %{"run_id" => run.id})
    end

    test "gives the run to the job it enqueues" do
      run = running_run(TestMigrations.Noop)

      {:ok, job} = Heron.recover_run(run)

      assert Heron.get_run(run.id).oban_job_id == job.id
    end

    test "leaves a run its owner's heartbeat touched after it was found" do
      run = running_run(TestMigrations.Noop)
      Repo.update_all(from(r in MigrationRun, where: r.id == ^run.id), set: [oban_job_id: 123])
      [observed] = Heron.list_orphaned_running_runs(@stale_seconds)

      assert :ok = Ownership.beat(%Heron.Run{id: run.id, oban_job_id: 123})

      assert Heron.recover_run(observed) == {:error, :no_longer_orphaned}
      assert Heron.get_run(run.id).oban_job_id == 123
      refute_enqueued(worker: RunMigration)
    end

    test "leaves a run handed to another job after it was found" do
      run = running_run(TestMigrations.Noop)
      [observed] = Heron.list_orphaned_running_runs(@stale_seconds)

      Repo.update_all(from(r in MigrationRun, where: r.id == ^run.id), set: [oban_job_id: 456])

      assert Heron.recover_run(observed) == {:error, :no_longer_orphaned}
      assert Heron.get_run(run.id).oban_job_id == 456
      refute_enqueued(worker: RunMigration)
    end

    test "leaves an unfinalized pending run its finalizer touched after it was found" do
      run = pending_run(TestMigrations.Noop)
      Repo.update_all(from(r in MigrationRun, where: r.id == ^run.id), set: [oban_job_id: 789])
      [observed] = Heron.list_orphaned_pending_runs(@stale_seconds)

      assert :ok = Ownership.beat(%Heron.Run{id: run.id, oban_job_id: 789})

      assert Heron.recover_run(observed) == {:error, :no_longer_orphaned}
      refute_enqueued(worker: FinalizeRun)
    end
  end

  describe "process/1" do
    test "re-enqueues a RunMigration for an orphaned :running run" do
      run = running_run(Heron.Test.Migrations.Example)

      assert :ok = perform_job(ResumeOrphanedRuns, %{})

      assert_enqueued(worker: RunMigration, args: %{"run_id" => run.id})
    end

    test "does not double-enqueue when a RunMigration for the run is already incomplete" do
      run = running_run(Heron.Test.Migrations.Example)

      assert :ok = perform_job(ResumeOrphanedRuns, %{})
      assert :ok = perform_job(ResumeOrphanedRuns, %{})

      enqueued =
        all_enqueued(worker: RunMigration)
        |> Enum.filter(&(&1.args["run_id"] == run.id))

      assert length(enqueued) == 1
    end

    test "re-enqueues a FinalizeRun for an unfinalized orphaned :pending run" do
      run = pending_run(Heron.Test.Migrations.Example)

      assert :ok = perform_job(ResumeOrphanedRuns, %{})

      assert_enqueued(worker: FinalizeRun, args: %{"run_id" => run.id})
    end

    test "re-enqueues a RunMigration for a finalized orphaned :pending run" do
      run = pending_run(Heron.Test.Migrations.Example)

      {1, _} =
        from(r in MigrationRun, where: r.id == ^run.id)
        |> Repo.update_all(set: [finalized_at: DateTime.utc_now()])

      assert :ok = perform_job(ResumeOrphanedRuns, %{})

      assert_enqueued(worker: RunMigration, args: %{"run_id" => run.id})
    end

    test "does nothing when there are no orphaned runs" do
      assert :ok = perform_job(ResumeOrphanedRuns, %{})
      refute_enqueued(worker: RunMigration)
      refute_enqueued(worker: FinalizeRun)
    end

    test "leaves an orphaned run whose migration isn't in this node's code for a node that has it" do
      {:ok, run} =
        Heron.create_run(%{
          migration_name: "Gone",
          migration_timestamp: "19990101000000",
          status: :running
        })

      {1, _} =
        from(r in MigrationRun, where: r.id == ^run.id)
        |> Repo.update_all(set: [updated_at: DateTime.add(DateTime.utc_now(), -(@stale_seconds + 60), :second)])

      log = ExUnit.CaptureLog.capture_log(fn -> assert :ok = perform_job(ResumeOrphanedRuns, %{}) end)

      assert %MigrationRun{status: :running} = Heron.get_run(run.id)
      assert log =~ "can't resume run"
      refute_enqueued(worker: RunMigration)
    end
  end
end
