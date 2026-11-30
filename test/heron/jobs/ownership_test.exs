defmodule Heron.Jobs.OwnershipTest do
  use Heron.DataCase, async: true

  alias Heron.Jobs.FinalizeRun
  alias Heron.Jobs.RunMigration
  alias Heron.Ownership
  alias Heron.Test.Fixtures.Batch
  alias Heron.Test.Fixtures.HangingBatch
  alias Heron.Test.Fixtures.Noop
  alias Heron.Test.Fixtures.Recording
  alias Heron.Test.Migrations.ErrorOnStart

  defp finalized(module) do
    {:ok, run} = Heron.begin_migration(module)
    {:ok, run} = Heron.finalize_run(run, module)
    run
  end

  defp enqueued_batch_job_ids(run) do
    [worker: RunMigration, args: %{"run_id" => run.id}] |> all_enqueued() |> Enum.map(& &1.id)
  end

  defp create_records(count) do
    for n <- 1..count do
      create(Heron.Run,
        migration_name: "batch_test_record",
        migration_timestamp: "2026030312000#{n}",
        status: :completed
      )
    end
  end

  test "finalizing gives the run to its first batch job" do
    run = finalized(Noop)

    assert [run.oban_job_id] == enqueued_batch_job_ids(run)
  end

  test "each batch hands the run to the job it enqueues" do
    create_records(2)
    run = finalized(Batch)

    Oban.drain_queue(queue: :heron, with_recursion: false)

    assert [next] = enqueued_batch_job_ids(run)
    assert Heron.get_run(run.id).oban_job_id == next
  end

  test "a job that doesn't own the run stands down without touching it" do
    run = finalized(Noop)

    assert {:cancel, message} = perform_job(RunMigration, %{run_id: run.id})

    assert message =~ "is now advanced by job #{run.oban_job_id}"
    assert %Heron.Run{status: :pending, batches_processed: 0} = Heron.get_run(run.id)
  end

  describe "a job run again while an earlier execution of it is still working" do
    setup do
      {:ok, run} =
        Heron.create_run(%{
          migration_name: "Noop",
          migration_timestamp: Noop.__migration_timestamp__(),
          status: :running
        })

      {:ok, first} = Ownership.claim_run(run.id, 123, 1)
      {:ok, second} = Ownership.claim_run(run.id, 123, 2)
      %{first: first, second: second}
    end

    test "the later execution owns the run", %{second: second} do
      assert %Heron.Run{oban_job_id: 123, oban_job_attempt: 2} = Heron.get_run(second.id)
    end

    test "the earlier execution's heartbeat finds the run lost", %{first: first} do
      assert Ownership.beat(first) == :lost
    end

    test "the earlier execution can't update the run", %{first: first} do
      assert {:terminal, _run} = Heron.update_active_run(first, %{batches_processed: 9})
      assert Heron.get_run(first.id).batches_processed == 0
    end

    test "the earlier execution can't hand the run on", %{first: first} do
      assert {:not_owner, _run} = Ownership.enqueue_next_batch(first)
    end

    test "the earlier execution can't claim it back", %{first: first} do
      assert {:not_owner, _run} = Ownership.claim_run(first.id, 123, 1)
    end
  end

  test "a job can claim a run no job owns" do
    {:ok, run} =
      Heron.create_run(%{migration_name: "Noop", migration_timestamp: Noop.__migration_timestamp__(), status: :running})

    assert {:ok, %Heron.Run{oban_job_id: 123}} = Ownership.claim_run(run.id, 123, 1)
  end

  describe "heartbeats" do
    defp finished_run(status, owner) do
      create(Heron.Run,
        migration_name: "Noop",
        migration_timestamp: Noop.__migration_timestamp__(),
        status: status,
        oban_job_id: owner
      )
    end

    test "a run that was stopped is lost" do
      run = finalized(Noop)
      {:ok, _stopped} = Heron.stop_run(run)

      assert Ownership.beat(%Heron.Run{id: run.id, oban_job_id: run.oban_job_id}) == :lost
    end

    test "a run its owner finished is done" do
      run = finished_run(:completed, 123)

      assert Ownership.beat(%Heron.Run{id: run.id, oban_job_id: 123}) == :done
    end

    test "a run that another job finished is lost" do
      run = finished_run(:completed, 456)

      assert Ownership.beat(%Heron.Run{id: run.id, oban_job_id: 123}) == :lost
    end

    test "a run that another job failed is lost" do
      run = finished_run(:failed, 456)

      assert Ownership.beat(%Heron.Run{id: run.id, oban_job_id: 123}) == :lost
    end

    test "a run handed to its next job is lost to the job that handed it over" do
      run = finalized(Noop)

      assert Ownership.beat(%Heron.Run{id: run.id, oban_job_id: run.oban_job_id + 1}) == :lost
    end

    @tag :capture_log
    test "stopping a run kills a process still working on it, even without a job" do
      create(Heron.Run, migration_name: "hanging_record", migration_timestamp: "20260303120001", status: :completed)
      name = :"heron_ownership_test_#{System.unique_integer([:positive])}"
      Process.register(self(), name)
      callers = [self()]

      spawn(fn ->
        Process.put(:"$callers", callers)
        Heron.run_now(HangingBatch, metadata: %{"notify" => Atom.to_string(name)}, heartbeat_ms: 20)
      end)

      assert_receive {:batch_started, worker}, 5_000
      ref = Process.monitor(worker)

      {:ok, _stopped} = Heron.stop_run(Heron.latest_run_for_timestamp(HangingBatch.__migration_timestamp__()))

      assert_receive {:DOWN, ^ref, :process, ^worker, :killed}, 2_000
    end
  end

  describe "a synchronous run" do
    @describetag :capture_log
    test "is killed once its run is handed to another job, even in the middle of a batch" do
      create(Heron.Run, migration_name: "hanging_record", migration_timestamp: "20260303120001", status: :completed)
      name = :"heron_ownership_test_#{System.unique_integer([:positive])}"
      Process.register(self(), name)
      callers = [self()]

      spawn(fn ->
        Process.put(:"$callers", callers)
        {:ok, run} = Heron.start_migration(HangingBatch, metadata: %{"notify" => Atom.to_string(name)})
        Heron.Runner.run(HangingBatch, run, fn _event -> :ok end, heartbeat_ms: 20)
      end)

      assert_receive {:batch_started, worker}, 5_000
      ref = Process.monitor(worker)

      run = Heron.latest_run_for_timestamp(HangingBatch.__migration_timestamp__())
      Repo.update_all(from(r in Heron.Run, where: r.id == ^run.id), set: [oban_job_id: 999])

      assert_receive {:DOWN, ^ref, :process, ^worker, :killed}, 2_000
    end
  end

  describe "a worker whose run another job took over" do
    setup do
      create(Heron.Run, migration_name: "recording_record", migration_timestamp: "20260303120002", status: :completed)
      run = finalized(Recording)
      assert_received :before_run
      stale_owner = run.oban_job_id
      Repo.update_all(from(j in Oban.Job, where: j.id == ^stale_owner), set: [state: "discarded"])
      {:ok, _recovery_job} = Heron.recover_run(run)

      %{stale: %{Heron.get_run(run.id) | oban_job_id: stale_owner}}
    end

    test "runs no further batch", %{stale: stale} do
      assert {:terminal, _run} = Heron.Runner.execute_batch(Recording, stale)
      refute_received {:migrated, _records}
    end

    test "runs no before_run hook", %{stale: stale} do
      assert {:terminal, _run} = Heron.Runner.maybe_before_run(Recording, %{stale | before_run_completed_at: nil})
      refute_received :before_run
    end

    test "its heartbeat finds the run lost", %{stale: stale} do
      assert Ownership.beat(%Heron.Run{id: stale.id, oban_job_id: stale.oban_job_id}) == :lost
    end
  end

  describe "finalizing" do
    test "enqueueing a finalizer gives it the run" do
      {:ok, run} = Heron.begin_migration(Noop)

      {:ok, job} = Heron.enqueue_finalize(run)

      assert Heron.get_run(run.id).oban_job_id == job.id
    end

    test "the finalizer that owns the run finalizes it" do
      {:ok, run} = Heron.start(Noop)

      assert %{success: 1} = Oban.drain_queue(queue: :heron, with_recursion: false)

      assert %Heron.Run{finalized_at: %DateTime{}, oban_job_id: owner} = Heron.get_run(run.id)
      assert [owner] == enqueued_batch_job_ids(run)
    end

    test "a finalizer that doesn't own the run stands down without touching it" do
      {:ok, run} = Heron.begin_migration(Noop)
      {:ok, job} = Heron.enqueue_finalize(run)

      assert {:cancel, message} = perform_job(FinalizeRun, %{run_id: run.id})

      assert message =~ "is now finalized by job #{job.id}"
      assert %Heron.Run{status: :pending, finalized_at: nil, oban_job_id: owner} = Heron.get_run(run.id)
      assert owner == job.id
    end

    test "a finalizer for a run already finalized leaves its owner alone" do
      run = finalized(Noop)

      assert {:cancel, message} = perform_job(FinalizeRun, %{run_id: run.id})

      assert message =~ "already finalized"
      assert Heron.get_run(run.id).oban_job_id == run.oban_job_id
    end
  end

  describe "after recovery gives an unfinalized run to a new finalizer" do
    setup do
      {:ok, run} = Heron.begin_migration(ErrorOnStart)
      {:ok, stale_job} = Heron.enqueue_finalize(run)
      Repo.update_all(from(j in Oban.Job, where: j.id == ^stale_job.id), set: [state: "discarded"])

      {:ok, replacement} = Heron.enqueue_finalize(run)

      %{stale: %{Heron.get_run(run.id) | oban_job_id: stale_job.id}, replacement: replacement}
    end

    test "the old finalizer doesn't fail the run", %{stale: stale, replacement: replacement} do
      assert {:cancel, :not_owner} = Heron.finalize_run(stale, ErrorOnStart)

      assert %Heron.Run{status: :pending, oban_job_id: owner} = Heron.get_run(stale.id)
      assert owner == replacement.id
    end

    test "the old finalizer can't finalize the run", %{stale: stale} do
      assert {:cancel, :not_owner} = Heron.finalize_run(stale, Noop)

      assert %Heron.Run{finalized_at: nil} = Heron.get_run(stale.id)
      assert enqueued_batch_job_ids(stale) == []
    end

    test "the old finalizer's heartbeat doesn't keep the run fresh", %{stale: stale, replacement: replacement} do
      assert {0, _} = Ownership.touch_run(%Heron.Run{id: stale.id, oban_job_id: stale.oban_job_id})
      assert {1, _} = Ownership.touch_run(%Heron.Run{id: stale.id, oban_job_id: replacement.id})
    end
  end

  describe "after recovery gives the run to a new job" do
    setup do
      run = finalized(Batch)
      stale_owner = run.oban_job_id
      Repo.update_all(from(j in Oban.Job, where: j.id == ^stale_owner), set: [state: "discarded"])

      {:ok, recovery_job} = Heron.recover_run(run)

      %{stale: %{Heron.get_run(run.id) | oban_job_id: stale_owner}, recovery_job: recovery_job}
    end

    test "the run belongs to the recovery job", %{stale: stale, recovery_job: recovery_job} do
      assert Heron.get_run(stale.id).oban_job_id == recovery_job.id
    end

    test "the old worker can't claim the run again", %{stale: stale} do
      assert {:not_owner, _run} = Ownership.claim_run(stale.id, stale.oban_job_id, 1)
    end

    test "the old worker can't enqueue another batch", %{stale: stale, recovery_job: recovery_job} do
      assert {:not_owner, _run} = Ownership.enqueue_next_batch(stale)
      assert enqueued_batch_job_ids(stale) == [recovery_job.id]
    end

    test "the old worker can't write progress", %{stale: stale} do
      assert {:terminal, _run} = Heron.update_active_run(stale, %{cursor: "stale"})
      assert Heron.get_run(stale.id).cursor == nil
    end

    test "the old worker's heartbeat doesn't keep the run fresh", %{stale: stale, recovery_job: recovery_job} do
      assert {0, _} = Ownership.touch_run(%Heron.Run{id: stale.id, oban_job_id: stale.oban_job_id})
      assert {1, _} = Ownership.touch_run(%Heron.Run{id: stale.id, oban_job_id: recovery_job.id})
    end
  end
end

defmodule Heron.Jobs.OwnershipHandoverTest do
  # The paused skip check reads this process from the application env.
  use Heron.DataCase, async: false

  alias Heron.Jobs.RunMigration
  alias Heron.Test.Fixtures.PausingSkip

  test "a worker whose run was handed over while it started stands down without writing" do
    {:ok, run} = Heron.begin_migration(PausingSkip)
    {:ok, run} = Heron.finalize_run(run, PausingSkip)
    put_heron_env(:pause_skip, self())

    worker = Task.async(fn -> Oban.drain_queue(queue: :heron, with_recursion: false) end)
    assert_receive {:paused, paused}, 5_000

    Repo.update_all(from(j in Oban.Job, where: j.id == ^run.oban_job_id), set: [state: "discarded"])
    {:ok, recovery_job} = Heron.recover_run(Heron.get_run(run.id))
    send(paused, :go)

    assert %{cancelled: 1} = Task.await(worker, 15_000)
    assert %Heron.Run{batches_processed: 0, oban_job_id: owner} = Heron.get_run(run.id)
    assert owner == recovery_job.id

    assert [recovery_job.id] ==
             [worker: RunMigration, args: %{"run_id" => run.id}] |> all_enqueued() |> Enum.map(& &1.id)
  end
end
