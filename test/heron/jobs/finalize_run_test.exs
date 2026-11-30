defmodule Heron.Jobs.FinalizeRunTest do
  use Heron.DataCase, async: true

  alias Heron.Jobs.FinalizeRun
  alias Heron.Jobs.RunMigration
  alias Heron.Run, as: MigrationRun
  alias Heron.Test.Fixtures, as: TestMigrations

  describe "process/1" do
    test "finalizes a :pending run and enqueues RunMigration on success" do
      {:ok, run} = Heron.begin_migration(TestMigrations.Backfill)

      assert {:ok, _finalized} =
               perform_job(FinalizeRun, %{
                 run_id: run.id
               })

      assert_enqueued(worker: RunMigration, args: %{"run_id" => run.id})
      assert %MigrationRun{status: :pending, total_count: count} = Heron.get_run(run.id)
      assert is_integer(count)
    end

    test "only enqueues one RunMigration when finalize executes twice for the same run" do
      {:ok, run} = Heron.begin_migration(TestMigrations.Backfill)

      assert {:ok, _finalized} =
               perform_job(FinalizeRun, %{
                 run_id: run.id
               })

      assert {:cancel, message} =
               perform_job(FinalizeRun, %{
                 run_id: run.id
               })

      assert message =~ "already finalized"

      jobs =
        all_enqueued(worker: RunMigration)
        |> Enum.filter(&(&1.args["run_id"] == run.id))

      assert length(jobs) == 1
    end

    test "flips :pending to :failed and broadcasts when the count cancels" do
      module = Heron.Test.Migrations.BackfillRaiseQueryCanceled
      {:ok, run} = Heron.begin_migration(module)

      Heron.Events.subscribe_all()

      assert {:error, :count_timeout} =
               perform_job(FinalizeRun, %{
                 run_id: run.id
               })

      assert %MigrationRun{status: :failed, error_message: message} = Heron.get_run(run.id)
      assert message =~ "Counting records before starting timed out"

      run_id = run.id
      assert_receive {:migration_failed, ^run_id, _data}
      refute_enqueued(worker: RunMigration, args: %{"run_id" => run.id})
    end

    test "cancels when the run was stopped between begin and finalize" do
      {:ok, run} = Heron.begin_migration(TestMigrations.Backfill)
      {:ok, _stopped} = Heron.stop_run(run)

      assert {:cancel, message} =
               perform_job(FinalizeRun, %{
                 run_id: run.id
               })

      assert message =~ "stopped"
      refute_enqueued(worker: RunMigration, args: %{"run_id" => run.id})
    end

    test "cancels when the run does not exist" do
      assert {:cancel, message} =
               perform_job(FinalizeRun, %{
                 run_id: "dm_run_nonexistent"
               })

      assert message =~ "not found"
    end

    test "marks :failed when a non-backfill total_count/0 raises" do
      module = Heron.Test.Migrations.ErrorOnStart
      {:ok, run} = Heron.begin_migration(module)

      assert {:error, {:start_failed, _}} =
               perform_job(FinalizeRun, %{
                 run_id: run.id
               })

      assert %MigrationRun{status: :failed, error_message: message} = Heron.get_run(run.id)
      assert message =~ "Failed to start migration"
    end
  end
end
