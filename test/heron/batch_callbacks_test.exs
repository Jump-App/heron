defmodule Heron.BatchCallbacksTest do
  use Heron.DataCase, async: true

  alias Heron.Jobs.RunMigration
  alias Heron.Runner
  alias Heron.Test.Fixtures.DynamicVerifying
  alias Heron.Test.Fixtures.LongThrottle
  alias Heron.Test.Fixtures.StopsItself

  defp record(name),
    do: create(Heron.Run, migration_name: name, migration_timestamp: "20260303120003", status: :completed)

  defp running(module, metadata) do
    {:ok, run} = Heron.begin_migration(module, metadata: metadata)
    {:ok, run} = Heron.finalize_run(run, module, enqueue: false)
    {:ok, run} = Heron.mark_run_running(run)
    run
  end

  describe "a run stopped mid-batch" do
    setup do
      record("stops_itself_record")
      :ok
    end

    test "doesn't start the batch callback after its records were fetched" do
      run = running(StopsItself, %{"stop_in" => "query"})

      assert {:terminal, %Heron.Run{status: :stopped}} = Runner.execute_batch(StopsItself, run)
      refute_received {:migrated, _records}
    end

    test "doesn't start verify/1 after the batch callback" do
      run = running(StopsItself, %{"stop_in" => "batch"})

      assert {:terminal, %Heron.Run{status: :stopped}} = Runner.execute_batch(StopsItself, run)
      assert_received {:migrated, _records}
      refute_received :verified
    end
  end

  test "a throttle of a second or more schedules the next batch's job, which owns the run" do
    record("long_throttle_record")
    record("long_throttle_record")
    {:ok, run} = Heron.begin_migration(LongThrottle)
    {:ok, run} = Heron.finalize_run(run, LongThrottle)

    assert %{success: 1} = Oban.drain_queue(queue: :heron, with_recursion: false)

    assert [%Oban.Job{state: "scheduled", scheduled_at: scheduled_at} = next] =
             all_enqueued(worker: RunMigration, args: %{"run_id" => run.id})

    assert DateTime.diff(scheduled_at, DateTime.utc_now()) in 3..5
    assert Heron.get_run(run.id).oban_job_id == next.id
  end

  test "a computed batches_to_verify is honoured" do
    record("dynamic_verifying_record")
    run = running(DynamicVerifying, %{})

    assert {:continue, _run, _ids} = Runner.execute_batch(DynamicVerifying, run)
    assert_received :verified
  end
end
