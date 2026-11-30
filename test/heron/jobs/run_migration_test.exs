defmodule Heron.Jobs.RunMigrationTest do
  use Heron.DataCase, async: true

  alias Heron.Jobs.RunMigration
  alias Heron.Runner
  alias Heron.Test.Fixtures, as: TestMigrations

  defp create_test_records(_context) do
    {:ok, record1} =
      Heron.create_run(%{
        migration_name: "batch_test_record",
        migration_timestamp: "10000000000001"
      })

    {:ok, record2} =
      Heron.create_run(%{
        migration_name: "batch_test_record",
        migration_timestamp: "10000000000002"
      })

    %{test_records: [record1, record2]}
  end

  defp create_failing_record(_context) do
    {:ok, record} =
      Heron.create_run(%{
        migration_name: "failing_test_record",
        migration_timestamp: "10000000000004"
      })

    %{failing_record: record}
  end

  describe "process/1 with empty query" do
    test "completes immediately when query returns no records" do
      mod = TestMigrations.Noop
      timestamp = mod.__migration_timestamp__()

      {:ok, run} =
        Heron.create_run(%{
          migration_name: "Noop",
          migration_timestamp: timestamp
        })

      assert :ok =
               perform_job(RunMigration, %{
                 run_id: run.id
               })

      run = Heron.get_run(run.id)
      assert run.status == :completed
      assert run.records_processed == 0
      assert %DateTime{} = run.completed_at

      entries = Heron.list_log_entries(run)
      messages = Enum.map(entries, & &1.message)
      assert "Migration started" in messages
      assert Enum.any?(messages, &String.contains?(&1, "completed"))
    end
  end

  describe "process/1 with missing run" do
    test "cancels when run does not exist" do
      assert {:cancel, _} =
               perform_job(RunMigration, %{
                 run_id: "dm_run_nonexistent"
               })
    end
  end

  describe "process/1 when the run is stopped mid-batch" do
    test "cancels without broadcasting a failure" do
      mod = TestMigrations.StopDuringBatch

      {:ok, run} =
        Heron.create_run(%{
          migration_name: "StopDuringBatch",
          migration_timestamp: mod.__migration_timestamp__(),
          status: :running
        })

      Heron.Events.subscribe(run.id)

      assert {:cancel, "Migration is already stopped"} =
               perform_job(RunMigration, %{run_id: run.id})

      assert Heron.get_run(run.id).status == :stopped

      refute_receive {:migration_failed, _id, _payload}, 100
    end

    test "does not enqueue another batch" do
      mod = TestMigrations.StopDuringBatch

      {:ok, run} =
        Heron.create_run(%{
          migration_name: "StopDuringBatch",
          migration_timestamp: mod.__migration_timestamp__(),
          status: :running
        })

      assert {:cancel, _} = perform_job(RunMigration, %{run_id: run.id})

      refute_enqueued(worker: RunMigration, args: %{"run_id" => run.id})
    end
  end

  describe "process/1 when the run finished concurrently" do
    test "does not broadcast started for a run completed by another writer" do
      mod = TestMigrations.Noop

      {:ok, run} =
        Heron.create_run(%{
          migration_name: "Noop",
          migration_timestamp: mod.__migration_timestamp__(),
          status: :running
        })

      Heron.Events.subscribe(run.id)

      {:ok, _} =
        Heron.update_active_run(run, %{status: :completed, completed_at: DateTime.utc_now()})

      assert {:cancel, "Migration is already completed"} =
               perform_job(RunMigration, %{run_id: run.id})

      refute_receive {:migration_started, _id, _payload}, 100
    end
  end

  describe "process/1 for a run that already reached a terminal state" do
    test "does not run before_run/1 for a failed run" do
      mod = TestMigrations.RecordsBeforeRun

      {:ok, run} =
        Heron.create_run(%{
          migration_name: "RecordsBeforeRun",
          migration_timestamp: mod.__migration_timestamp__(),
          status: :running
        })

      {:ok, _} = Runner.fail_run(run, "boom", Runner.default_on_log(), %{kind: "test"})
      :persistent_term.erase({mod, run.id})

      assert {:cancel, "Migration is already failed"} =
               perform_job(RunMigration, %{run_id: run.id})

      assert catch_error(:persistent_term.get({mod, run.id}))
      assert Heron.get_run(run.id).before_run_completed_at == nil
    end
  end

  describe "process/1 with stopped run" do
    test "does not call skip?/0" do
      mod = TestMigrations.RecordsSkip

      {:ok, run} =
        Heron.create_run(%{
          migration_name: "RecordsSkip",
          migration_timestamp: mod.__migration_timestamp__(),
          status: :stopped
        })

      :persistent_term.erase({mod, self()})

      assert {:cancel, "Migration is already stopped"} =
               perform_job(RunMigration, %{run_id: run.id})

      assert catch_error(:persistent_term.get({mod, self()}))
    end

    test "stops without processing" do
      mod = TestMigrations.Noop
      timestamp = mod.__migration_timestamp__()

      {:ok, run} =
        Heron.create_run(%{
          migration_name: "Noop",
          migration_timestamp: timestamp,
          status: :stopped
        })

      assert {:cancel, "Migration is already stopped"} =
               perform_job(RunMigration, %{
                 run_id: run.id
               })
    end
  end

  describe "process/1 batch processing" do
    setup [:create_test_records]

    test "processes records in batches and enqueues next job" do
      mod = TestMigrations.Batch
      timestamp = mod.__migration_timestamp__()

      {:ok, run} =
        Heron.create_run(%{
          migration_name: "Batch",
          migration_timestamp: timestamp
        })

      assert :ok =
               perform_job(RunMigration, %{
                 run_id: run.id
               })

      run = Heron.get_run(run.id)
      assert run.status == :running
      assert run.batches_processed == 1
      assert run.records_processed == 1

      assert_enqueued(
        worker: RunMigration,
        args: %{
          "run_id" => run.id
        }
      )
    end
  end

  describe "process/1 batch failure" do
    setup [:create_failing_record]

    test "marks run as failed when migrate_batch returns an error" do
      mod = TestMigrations.Failing
      timestamp = mod.__migration_timestamp__()

      {:ok, run} =
        Heron.create_run(%{
          migration_name: "Failing",
          migration_timestamp: timestamp
        })

      assert {:cancel, _} =
               perform_job(RunMigration, %{
                 run_id: run.id
               })

      run = Heron.get_run(run.id)
      assert run.status == :failed
      assert run.error_message =~ "something broke"
    end
  end

  describe "process/1 failure during verification" do
    setup do
      Heron.TestRepo.query!("""
      CREATE TABLE datamigration_verify_records (
        id integer PRIMARY KEY,
        processed boolean NOT NULL DEFAULT false
      )
      """)

      Heron.TestRepo.query!("INSERT INTO datamigration_verify_records (id, processed) VALUES (1, false), (2, false)")

      :ok
    end

    test "fails the run without enqueuing another batch" do
      mod = TestMigrations.VerifyFailing

      {:ok, run} =
        Heron.create_run(%{
          migration_name: "VerifyFailing",
          migration_timestamp: mod.__migration_timestamp__()
        })

      assert {:cancel, "verify failed for batch 1" <> _} =
               perform_job(RunMigration, %{run_id: run.id})

      refute_enqueued(worker: RunMigration)

      run = Heron.get_run(run.id)
      assert run.status == :failed
      assert %{"hook" => "verify", "kind" => "verification_mismatch"} = run.error
    end
  end

  describe "process/1 before_run failure" do
    test "marks the run as failed" do
      mod = TestMigrations.BeforeRunFailing
      timestamp = mod.__migration_timestamp__()

      {:ok, run} =
        Heron.create_run(%{
          migration_name: "BeforeRunFailing",
          migration_timestamp: timestamp
        })

      assert {:cancel, "before_run failed: \"setup blew up\""} =
               perform_job(RunMigration, %{
                 run_id: run.id
               })

      run = Heron.get_run(run.id)
      assert run.status == :failed
      assert run.error_message == "before_run failed: \"setup blew up\""
    end

    test "records a classification the owner notification can report" do
      mod = TestMigrations.BeforeRunFailing
      timestamp = mod.__migration_timestamp__()

      {:ok, run} =
        Heron.create_run(%{
          migration_name: "BeforeRunFailing",
          migration_timestamp: timestamp
        })

      perform_job(RunMigration, %{run_id: run.id})

      assert %{"hook" => "before_run", "kind" => "string"} = Heron.get_run(run.id).error
    end

    test "does not re-run before_run for a resumed run whose hook already finished" do
      mod = TestMigrations.BeforeRunResumeFailing

      {:ok, run} = Heron.begin_migration(mod)

      {:ok, _run} =
        Heron.update_run(run, %{
          batches_processed: 1,
          records_processed: 10,
          before_run_completed_at: DateTime.utc_now()
        })

      {:ok, stopped} = Heron.stop_run(Heron.get_run(run.id))
      {:ok, resumed} = Heron.resume(stopped)

      assert %DateTime{} = resumed.before_run_completed_at
      assert %{failure: 0, cancelled: 0} = Oban.drain_queue(queue: :heron)
      assert Heron.get_run(resumed.id).status != :failed
    end
  end

  describe "process/1 with skip" do
    test "marks run as completed without processing" do
      mod = TestMigrations.Skippable
      timestamp = mod.__migration_timestamp__()

      {:ok, run} =
        Heron.create_run(%{
          migration_name: "Skippable",
          migration_timestamp: timestamp
        })

      assert {:cancel, "Migration skipped"} =
               perform_job(RunMigration, %{
                 run_id: run.id
               })

      run = Heron.get_run(run.id)
      assert run.status == :completed
      assert %DateTime{} = run.completed_at

      entries = Heron.list_log_entries(run)
      assert Enum.any?(entries, &(&1.message == "Migration skipped"))
    end
  end

  describe "process/1 with transaction" do
    test "processes records within a transaction" do
      mod = TestMigrations.Transactional
      timestamp = mod.__migration_timestamp__()

      {:ok, _record} =
        Heron.create_run(%{
          migration_name: "transactional_test_record",
          migration_timestamp: "10000000000010"
        })

      {:ok, run} =
        Heron.create_run(%{
          migration_name: "Transactional",
          migration_timestamp: timestamp
        })

      assert :ok =
               perform_job(RunMigration, %{
                 run_id: run.id
               })

      run = Heron.get_run(run.id)
      assert run.status == :running
      assert run.records_processed > 0
      assert run.batches_processed > 0
    end
  end
end
