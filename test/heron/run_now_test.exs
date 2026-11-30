defmodule Heron.RunNowTest do
  use Heron.DataCase, async: true

  alias Heron.Test.Fixtures.Crashing
  alias Heron.Test.Fixtures.EarlierChild
  alias Heron.Test.Fixtures.HandedOverThenCrashes
  alias Heron.Test.Fixtures.LaterParent
  alias Heron.Test.Fixtures.Noop
  alias Heron.Test.Fixtures.SlowBeforeRun

  test "runs a migration to completion" do
    assert :ok = Heron.run_now(Noop)

    assert %Heron.Run{status: :completed, total_count: nil} =
             Heron.latest_run_for_timestamp(Noop.__migration_timestamp__())

    refute_enqueued(worker: Heron.Jobs.RunMigration)
  end

  test "refuses a migration whose dependencies haven't completed" do
    assert {:error, {:dependencies_incomplete, ["LaterParent"]}} = Heron.run_now(EarlierChild)

    assert Heron.latest_run_for_timestamp(EarlierChild.__migration_timestamp__()) == nil
  end

  test "runs a migration once its dependencies have completed" do
    assert :ok = Heron.run_now(LaterParent)
    assert :ok = Heron.run_now(EarlierChild)
  end

  test "fails the run when a batch raises" do
    create(Heron.Run, migration_name: "crashing_test_record", migration_timestamp: "19990101000000", status: :completed)

    assert {:error, message} = Heron.run_now(Crashing)

    assert message =~ "bad record"

    assert %Heron.Run{status: :failed, error: %{"kind" => "ArgumentError"}} =
             Heron.latest_run_for_timestamp(Crashing.__migration_timestamp__())
  end

  test "keeps a long-running run fresh while it runs" do
    Process.register(self(), :heron_slow_before_run_test)

    assert :ok = Heron.run_now(SlowBeforeRun, heartbeat_ms: 20)

    assert_received {:before_run, updated_at_when_started, updated_at_during_hook}
    assert DateTime.after?(updated_at_during_hook, updated_at_when_started)
  end

  test "fails the run when counting its records raises" do
    assert {:error, {:start_failed, "count exploded"}} = Heron.run_now(Heron.Test.Fixtures.BackfillQueryRaises)

    assert %Heron.Run{status: :failed} =
             Heron.latest_run_for_timestamp(Heron.Test.Fixtures.BackfillQueryRaises.__migration_timestamp__())
  end

  test "a crash doesn't fail a run that was handed to another job meanwhile" do
    create(Heron.Run, migration_name: "handed_over_record", migration_timestamp: "20260303120009", status: :completed)

    assert {:error, "Run crashed: crashed after the handover"} = Heron.run_now(HandedOverThenCrashes)

    assert %Heron.Run{status: :running, oban_job_id: owner} =
             Heron.latest_run_for_timestamp(HandedOverThenCrashes.__migration_timestamp__())

    assert owner == HandedOverThenCrashes.replacement_job_id()
  end

  test "refuses a migration that already completed" do
    assert :ok = Heron.run_now(Noop)

    assert {:error, :already_completed} = Heron.run_now(Noop)
  end
end
