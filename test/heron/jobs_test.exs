defmodule Heron.JobsTest do
  # Workers are global config.
  use Heron.DataCase, async: false

  alias Heron.Ownership
  alias Heron.Test.CustomFinalizeRun
  alias Heron.Test.CustomRunMigration
  alias Heron.Test.Fixtures.Noop

  setup do
    put_heron_env(:workers, run_migration: CustomRunMigration, finalize_run: CustomFinalizeRun)
    :ok
  end

  test "enqueues configured worker modules with Heron's own options" do
    {:ok, run} = Heron.start(Noop)

    assert [job] = all_enqueued(worker: CustomFinalizeRun, args: %{"run_id" => run.id})
    assert job.queue == "heron"
    assert job.max_attempts == 1
  end

  test "a configured worker runs the job through Heron" do
    {:ok, run} = Heron.start(Noop)

    assert %{success: 1} = Oban.drain_queue(queue: :heron, with_recursion: false)
    assert_enqueued(worker: CustomRunMigration, args: %{"run_id" => run.id})
    assert %{success: 1} = Oban.drain_queue(queue: :heron)
    assert %Heron.Run{status: :completed} = Heron.get_run(run.id)
  end

  test "stopping a run cancels the configured workers' jobs" do
    {:ok, run} = Heron.start(Noop)

    assert {:ok, _run} = Heron.stop_run(run)

    assert [%{state: "cancelled"}] = Repo.all(from(j in Oban.Job, where: j.worker == ^inspect(CustomFinalizeRun)))
  end

  test "a batch worker's own uniqueness doesn't stop the next batch from being enqueued" do
    put_heron_env(:workers, run_migration: Heron.Test.UniqueRunMigration)
    {:ok, run} = Heron.begin_migration(Noop)

    {:ok, _first} = Oban.insert(Ownership.run_job(run))
    {:ok, second} = Oban.insert(Ownership.run_job(run))

    refute second.conflict?
    assert length(all_enqueued(worker: Heron.Test.UniqueRunMigration)) == 2
  end

  test "orphan detection looks for the configured workers' jobs" do
    {:ok, run} = Heron.begin_migration(Noop)
    {:ok, _job} = Heron.enqueue_finalize(run)
    stale = DateTime.add(DateTime.utc_now(), -3600)
    Repo.update_all(from(r in Heron.Run, where: r.id == ^run.id), set: [updated_at: stale])

    assert Heron.list_orphaned_pending_runs(600) == []
  end
end
