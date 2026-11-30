defmodule Heron.Jobs.StartNextTest do
  use Heron.DataCase, async: true

  import ParameterizedTest

  alias Heron.Jobs.FinalizeRun
  alias Heron.Jobs.StartNext
  alias Heron.Run, as: MigrationRun
  alias Heron.Starts
  alias Heron.Test.Fixtures, as: TestMigrations

  defp entry(module), do: {module, module.__migration_timestamp__()}

  defp run(module, status) do
    Heron.create_run(%{
      migration_name: module |> Module.split() |> List.last(),
      migration_timestamp: module.__migration_timestamp__(),
      status: status
    })
  end

  describe "begin_when_idle/1" do
    param_test "starts nothing for a migration that has run before",
               """
               | status      |
               | ----------- |
               | :stopped    |
               | :failed     |
               | :completed  |
               """,
               %{status: status} do
      create(MigrationRun,
        migration_name: "Noop",
        migration_timestamp: TestMigrations.Noop.__migration_timestamp__(),
        status: status
      )

      assert Starts.begin_when_idle(TestMigrations.Noop) == {:error, :already_run}
    end

    test "starts nothing while another migration's run is active" do
      {:ok, _active} = Heron.begin_migration(TestMigrations.Noop)

      assert Starts.begin_when_idle(TestMigrations.DepSkippedParent) == {:error, :run_active}
      assert Heron.latest_run_for_timestamp(TestMigrations.DepSkippedParent.__migration_timestamp__()) == nil
    end
  end

  describe "start_one/2" do
    test "skips a migration whose eligibility check raises and starts the next one" do
      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert StartNext.start_one([entry(TestMigrations.BrokenWindow), entry(TestMigrations.Noop)]) == :started
        end)

      assert log =~ "couldn't check whether to start BrokenWindow"

      assert %MigrationRun{status: :pending} =
               Heron.latest_run_for_timestamp(TestMigrations.Noop.__migration_timestamp__())
    end

    test "starts a single eligible migration and enqueues finalize" do
      assert StartNext.start_one([entry(TestMigrations.Noop)]) == :started

      run = Heron.latest_run_for_timestamp(TestMigrations.Noop.__migration_timestamp__())
      assert %MigrationRun{status: :pending} = run
      assert_enqueued(worker: FinalizeRun, args: %{"run_id" => run.id})
    end

    test "starts only one migration even when several are eligible" do
      eligible = [entry(TestMigrations.Noop), entry(TestMigrations.Backfill)]

      assert StartNext.start_one(eligible) == :started

      started =
        Enum.count(eligible, fn {_module, ts} ->
          match?(%MigrationRun{}, Heron.latest_run_for_timestamp(ts))
        end)

      assert started == 1
    end

    test "does not start anything while a migration is already active" do
      run(TestMigrations.Backfill, :running)

      assert StartNext.start_one([entry(TestMigrations.Noop)]) == :none

      assert Heron.latest_run_for_timestamp(TestMigrations.Noop.__migration_timestamp__()) == nil
      refute_enqueued(worker: FinalizeRun)
    end

    test "skips migrations that mark themselves skip?" do
      assert StartNext.start_one([entry(TestMigrations.Skippable)]) == :none

      assert Heron.latest_run_for_timestamp(TestMigrations.Skippable.__migration_timestamp__()) == nil
      refute_enqueued(worker: FinalizeRun)
    end

    test "skips a migration that has any run record, regardless of status" do
      for status <- [:completed, :failed, :stopped] do
        module = TestMigrations.Noop
        run(module, status)

        assert StartNext.start_one([entry(module)]) == :none

        assert %MigrationRun{status: ^status} =
                 Heron.latest_run_for_timestamp(module.__migration_timestamp__())

        Repo.delete_all(MigrationRun)
      end

      refute_enqueued(worker: FinalizeRun)
    end

    test "starts a migration whose only run record is a disposable :preview_failed row" do
      run(TestMigrations.Noop, :preview_failed)

      assert StartNext.start_one([entry(TestMigrations.Noop)]) == :started

      assert %MigrationRun{status: :pending} =
               Heron.latest_run_for_timestamp(TestMigrations.Noop.__migration_timestamp__())
    end

    test "does not start a dependent until its dependency has completed" do
      assert StartNext.start_one([entry(TestMigrations.DepMiddle)]) == :none
      assert Heron.latest_run_for_timestamp(TestMigrations.DepMiddle.__migration_timestamp__()) == nil
      refute_enqueued(worker: FinalizeRun)
    end

    test "starts a dependent once its dependency is completed" do
      run(TestMigrations.DepRoot, :completed)

      assert StartNext.start_one([entry(TestMigrations.DepMiddle)]) == :started

      assert %MigrationRun{status: :pending} =
               Heron.latest_run_for_timestamp(TestMigrations.DepMiddle.__migration_timestamp__())
    end

    test "skips an ineligible leading migration and starts the next eligible one" do
      assert StartNext.start_one([
               entry(TestMigrations.Skippable),
               entry(TestMigrations.Noop)
             ]) == :started

      assert %MigrationRun{status: :pending} =
               Heron.latest_run_for_timestamp(TestMigrations.Noop.__migration_timestamp__())
    end

    test "does not start a migration while its start window is closed" do
      now = ~U[2026-09-30 12:00:00Z]

      assert StartNext.start_one([entry(TestMigrations.OffPeakOnly)], now) == :none
      assert Heron.latest_run_for_timestamp(TestMigrations.OffPeakOnly.__migration_timestamp__()) == nil
      refute_enqueued(worker: FinalizeRun)
    end

    test "starts a migration while its start window is open" do
      now = ~U[2026-09-30 20:00:00Z]

      assert StartNext.start_one([entry(TestMigrations.OffPeakOnly)], now) == :started
    end

    test "starts a migration without a start window at any time" do
      now = ~U[2026-09-30 12:00:00Z]

      assert StartNext.start_one([entry(TestMigrations.Noop)], now) == :started
    end
  end
end
