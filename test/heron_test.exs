defmodule HeronTest do
  use Heron.DataCase, async: true

  import ParameterizedTest

  alias Heron.Jobs.FinalizeRun
  alias Heron.Jobs.RunMigration
  alias Heron.LogEntry
  alias Heron.Run, as: MigrationRun
  alias Heron.Test.Fixtures, as: TestMigrations

  describe "create_run/1" do
    test "creates a migration run with valid attrs" do
      assert {:ok, %MigrationRun{} = run} =
               Heron.create_run(%{
                 migration_name: "BackfillEmails",
                 migration_timestamp: "20260305120000"
               })

      assert run.migration_name == "BackfillEmails"
      assert run.migration_timestamp == "20260305120000"
      assert run.status == :pending
      assert run.batches_processed == 0
      assert run.records_processed == 0
    end

    test "returns error with invalid attrs" do
      assert {:error, changeset} = Heron.create_run(%{})
      assert errors_on(changeset).migration_name
      assert errors_on(changeset).migration_timestamp
    end

    test "rejects a second active run for the same migration timestamp" do
      attrs = %{migration_name: "BackfillEmails", migration_timestamp: "20260305120000", status: :running}
      assert {:ok, _run} = Heron.create_run(attrs)

      assert {:error, changeset} = Heron.create_run(%{attrs | status: :pending})
      assert errors_on(changeset).migration_timestamp
    end

    test "allows a new run once the prior run is no longer active" do
      ts = "20260305120000"

      {:ok, run} =
        Heron.create_run(%{migration_name: "BackfillEmails", migration_timestamp: ts, status: :running})

      {:ok, _} = Heron.update_run(run, %{status: :completed})

      assert {:ok, _new} =
               Heron.create_run(%{migration_name: "BackfillEmails", migration_timestamp: ts, status: :pending})
    end
  end

  describe "get_run/1" do
    test "returns the run by id" do
      run = create(MigrationRun)
      assert Heron.get_run(run.id).id == run.id
    end

    test "returns nil for nil" do
      assert Heron.get_run(nil) == nil
    end

    test "returns nil for non-existent id" do
      assert Heron.get_run("dm_run_nonexistent") == nil
    end
  end

  describe "get_run_by/1" do
    test "returns the run matching attrs" do
      run = create(MigrationRun, migration_timestamp: "20260305120000")
      assert Heron.get_run_by(migration_timestamp: "20260305120000").id == run.id
    end

    test "returns nil when no match" do
      assert Heron.get_run_by(migration_timestamp: "99990101000000") == nil
    end
  end

  describe "update_run/2" do
    test "updates status and progress fields" do
      run = create(MigrationRun)

      assert {:ok, updated} =
               Heron.update_run(run, %{
                 status: :running,
                 batches_processed: 5,
                 records_processed: 500,
                 cursor: "usr_abc123"
               })

      assert updated.status == :running
      assert updated.batches_processed == 5
      assert updated.records_processed == 500
      assert updated.cursor == "usr_abc123"
    end

    test "returns error for invalid update" do
      run = create(MigrationRun)
      assert {:error, changeset} = Heron.update_run(run, %{batches_processed: -1})
      assert errors_on(changeset).batches_processed
    end
  end

  describe "list_runs/1" do
    test "returns all runs ordered by most recent first" do
      run1 = create(MigrationRun, migration_timestamp: "20260301000000")
      run2 = create(MigrationRun, migration_timestamp: "20260302000000")

      ids = Heron.list_runs() |> Enum.map(& &1.id)

      assert [run2.id, run1.id] == ids
    end

    test "filters by status" do
      create(MigrationRun, status: :pending)
      running = create(MigrationRun, migration_timestamp: "20260302000000", status: :running)

      runs = Heron.list_runs(%{status: :running})
      assert length(runs) == 1
      assert hd(runs).id == running.id
    end

    test "filters by migration_timestamp" do
      create(MigrationRun, migration_timestamp: "20260301000000")
      target = create(MigrationRun, migration_timestamp: "20260302000000")

      runs = Heron.list_runs(%{migration_timestamp: "20260302000000"})
      assert length(runs) == 1
      assert hd(runs).id == target.id
    end

    test "returns at most :limit runs, newest first" do
      create(MigrationRun, migration_timestamp: "20260301000000")
      second = create(MigrationRun, migration_timestamp: "20260302000000")
      third = create(MigrationRun, migration_timestamp: "20260303000000")

      assert Enum.map(Heron.list_runs(%{limit: 2}), & &1.id) == [third.id, second.id]
    end
  end

  describe "latest_run_for_timestamp/1" do
    test "returns the most recent run for a timestamp" do
      # Only one run may be active per timestamp, so the earlier one is terminal.
      create(MigrationRun, migration_timestamp: "20260305120000", status: :failed)
      latest = create(MigrationRun, migration_timestamp: "20260305120000")

      result = Heron.latest_run_for_timestamp("20260305120000")
      assert result.id == latest.id
    end

    test "returns nil when no runs exist for timestamp" do
      assert Heron.latest_run_for_timestamp("99990101000000") == nil
    end

    test "goes by insertion order, not by the clock of the node that inserted it" do
      ts = Heron.Test.Fixtures.Reversible.__migration_timestamp__()
      create(MigrationRun, migration_timestamp: ts, status: :completed, inserted_at: ~U[2026-01-02 00:00:00.000000Z])

      revert =
        create(MigrationRun,
          migration_timestamp: ts,
          status: :completed,
          direction: :reverse,
          inserted_at: ~U[2026-01-01 00:00:00.000000Z]
        )

      assert Heron.latest_run_for_timestamp(ts).id == revert.id
      assert %{latest_run: %MigrationRun{id: id}, applied: false} = Heron.get_migration(ts)
      assert id == revert.id
    end
  end

  describe "log/3" do
    test "creates a log entry for a run" do
      run = create(MigrationRun)

      assert {:ok, %LogEntry{} = entry} = Heron.log(run, :info, "Batch 1 processed")
      assert entry.run_id == run.id
      assert entry.level == :info
      assert entry.message == "Batch 1 processed"
    end

    test "supports all log levels" do
      run = create(MigrationRun)

      assert {:ok, %{level: :info}} = Heron.log(run, :info, "info msg")
      assert {:ok, %{level: :warning}} = Heron.log(run, :warning, "warning msg")
      assert {:ok, %{level: :error}} = Heron.log(run, :error, "error msg")
    end
  end

  describe "dry_run/1" do
    test "returns the database's message when the query fails" do
      assert {:error, {:query_failed, message}} = Heron.dry_run(TestMigrations.MissingTableBackfill)
      assert message =~ ~s(relation "heron_missing_table" does not exist)
    end

    test "returns count and empty sample when no records match" do
      assert {:ok, result} = Heron.dry_run(Heron.Test.Fixtures.Noop)

      assert result.total_count == 0
      assert result.sample == []
      assert result.sample_count == 0
    end

    test "returns matching records as sample" do
      create(MigrationRun, migration_name: "batch_test_record")

      assert {:ok, result} = Heron.dry_run(Heron.Test.Fixtures.Batch)

      assert result.total_count == 1
      assert result.sample_count == 1
      assert length(result.sample) == 1
    end

    test "respects sample_size option" do
      create(MigrationRun, migration_name: "batch_test_record")
      create(MigrationRun, migration_name: "batch_test_record", migration_timestamp: "20260302000000")

      assert {:ok, result} =
               Heron.dry_run(Heron.Test.Fixtures.Batch, sample_size: 1)

      assert result.total_count == 2
      assert result.sample_count == 1
    end

    test "passes metadata to query execution" do
      create(MigrationRun, migration_name: "targeted_record")
      create(MigrationRun, migration_name: "other_record", migration_timestamp: "20260302000000")

      assert {:ok, result} =
               Heron.dry_run(TestMigrations.MetadataScoped,
                 metadata: %{"target_name" => "targeted_record"}
               )

      assert result.total_count == 1
      assert result.sample_count == 1
    end

    test "supports preview without total_count" do
      create(MigrationRun, migration_name: "batch_test_record")

      assert {:ok, result} = Heron.dry_run(TestMigrations.DryRunWithoutCount)

      assert result.total_count == nil
      assert result.sample_count == 1
      assert length(result.sample) == 1
    end

    test "returns error when migration is skipped" do
      assert {:error, :skipped} = Heron.dry_run(TestMigrations.Skippable)
    end

    test "returns :timeout when the query raises a DBConnection.ConnectionError" do
      assert {:error, :timeout} =
               Heron.dry_run(Heron.Test.Migrations.RaiseInQuery)
    end

    test "returns :timeout when the query raises Postgrex.Error with :query_canceled" do
      assert {:error, :timeout} =
               Heron.dry_run(Heron.Test.Migrations.RaiseQueryCanceled)
    end

    test "returns :timeout when the query outlives the given budget" do
      assert {:error, :timeout} =
               Heron.dry_run(Heron.Test.Migrations.SlowQuery, budget_ms: 50)
    end

    test "persists a :preview_failed run when the query outlives the given budget" do
      module = Heron.Test.Migrations.SlowQuery

      assert {:error, :timeout} = Heron.dry_run(module, budget_ms: 50)

      assert Heron.TestRepo.exists?(
               from(r in MigrationRun,
                 where: r.migration_timestamp == ^module.__migration_timestamp__() and r.status == :preview_failed
               )
             )
    end

    test "counts database work in the migration's query/1 against the budget" do
      assert {:error, :timeout} =
               Heron.dry_run(Heron.Test.Migrations.SlowQueryBuilder,
                 budget_ms: 50,
                 record_failure: false
               )
    end

    test "persists no :preview_failed run on failure when record_failure is false" do
      module = Heron.Test.Migrations.SlowQuery

      assert {:error, :timeout} = Heron.dry_run(module, budget_ms: 50, record_failure: false)

      refute Heron.TestRepo.exists?(
               from(r in MigrationRun,
                 where: r.migration_timestamp == ^module.__migration_timestamp__() and r.status == :preview_failed
               )
             )
    end

    test "persists a :preview_failed run with the friendly message on failure" do
      module = Heron.Test.Migrations.RaiseQueryCanceled
      assert {:error, :timeout} = Heron.dry_run(module)

      run =
        from(r in MigrationRun,
          where:
            r.migration_timestamp == ^module.__migration_timestamp__() and
              r.status == :preview_failed,
          order_by: [desc: r.inserted_at],
          limit: 1
        )
        |> Heron.TestRepo.one()

      assert %MigrationRun{} = run
      assert run.error_message =~ "Database query timed out"
      assert run.started_at
      assert run.completed_at
    end

    test "successful dry_run clears the :preview_failed rows snapshotted before it started" do
      module = Heron.Test.Fixtures.Noop
      timestamp = module.__migration_timestamp__()

      pre_existing =
        create(MigrationRun,
          migration_name: "Noop",
          migration_timestamp: timestamp,
          status: :preview_failed,
          error_message: "Database query timed out."
        )

      assert {:ok, _result} = Heron.dry_run(module)

      refute Heron.TestRepo.get(MigrationRun, pre_existing.id)
    end
  end

  describe "format_db_error/1" do
    test "formats :timeout reason as friendly copy referencing query_timeout_ms" do
      error = %DBConnection.ConnectionError{
        message: "tcp recv",
        reason: :timeout,
        severity: :error
      }

      message = Heron.format_db_error(error)
      assert message =~ "Database query timed out"
      assert message =~ "query_timeout_ms"
    end

    test "formats :queue_timeout reason as a timeout message" do
      error = %DBConnection.ConnectionError{
        message: "queue dropped",
        reason: :queue_timeout,
        severity: :error
      }

      assert Heron.format_db_error(error) =~ "Database query timed out"
    end

    test "formats non-timeout connection errors as unavailable" do
      error = %DBConnection.ConnectionError{
        message: "connection refused",
        reason: :badarg,
        severity: :error
      }

      assert Heron.format_db_error(error) =~ "Database connection failed"
    end

    test "unwraps an exit-tuple wrapping a DBConnection.ConnectionError" do
      error = %DBConnection.ConnectionError{
        message: "x",
        reason: :timeout,
        severity: :error
      }

      assert Heron.format_db_error({error, []}) =~ "Database query timed out"
    end

    test "formats Postgrex.Error with :query_canceled as a timeout message" do
      error = %Postgrex.Error{
        postgres: %{
          code: :query_canceled,
          message: "canceling statement due to user request",
          pg_code: "57014",
          severity: "ERROR"
        }
      }

      message = Heron.format_db_error(error)
      assert message =~ "Database query timed out"
      assert message =~ "query_timeout_ms"
    end

    test "formats Postgrex.Error with another code as a query failure" do
      error = %Postgrex.Error{
        postgres: %{
          code: :undefined_table,
          message: "relation \"nope\" does not exist",
          pg_code: "42P01",
          severity: "ERROR"
        }
      }

      assert Heron.format_db_error(error) =~ "Database query failed"
    end

    test "unwraps an exit-tuple wrapping a Postgrex.Error" do
      error = %Postgrex.Error{
        postgres: %{
          code: :query_canceled,
          message: "canceling statement due to user request",
          pg_code: "57014",
          severity: "ERROR"
        }
      }

      assert Heron.format_db_error({error, []}) =~ "Database query timed out"
    end

    test "falls back to inspect for unknown shapes" do
      assert Heron.format_db_error(:weird) == ":weird"
    end
  end

  describe "start_migration/1" do
    test "keeps the database's message when the count's query fails" do
      assert {:error, {:count_failed, message}} = Heron.start_migration(TestMigrations.MissingTableBackfill)
      assert message =~ ~s(relation "heron_missing_table" does not exist)

      assert %MigrationRun{status: :failed, error_message: error_message} =
               Heron.latest_run_for_timestamp(TestMigrations.MissingTableBackfill.__migration_timestamp__())

      assert error_message =~ ~s(relation "heron_missing_table" does not exist)
      refute error_message =~ "unavailable"
    end

    test "finalizes the run without enqueueing its first batch" do
      assert {:ok, %MigrationRun{finalized_at: %DateTime{}} = run} = Heron.start_migration(TestMigrations.Noop)

      refute_enqueued(worker: RunMigration, args: %{"run_id" => run.id})
    end

    test "resumes cursor and counters from the latest stopped run" do
      create(MigrationRun,
        migration_name: "CursorResumeCleanup",
        migration_timestamp: TestMigrations.CursorResumeCleanup.__migration_timestamp__(),
        status: :stopped,
        cursor: "1",
        batches_processed: 4,
        records_processed: 120
      )

      assert {:ok, run} = Heron.start_migration(TestMigrations.CursorResumeCleanup)

      run = Heron.get_run(run.id)
      assert run.status == :pending
      assert run.cursor == "1"
      assert run.batches_processed == 4
      assert run.records_processed == 120
    end

    test "fresh backfill start sets total_count and initializes counters" do
      create(MigrationRun,
        migration_name: "Backfill Example",
        migration_timestamp: "20260101000001"
      )

      create(MigrationRun,
        migration_name: "Backfill Example",
        migration_timestamp: "20260101000002"
      )

      assert {:ok, run} = Heron.start_migration(TestMigrations.Backfill)

      run = Heron.get_run(run.id)
      assert run.total_count == 2
      assert is_nil(run.cursor)
      assert run.batches_processed == 0
      assert run.records_processed == 0
      assert run.status == :pending
    end

    test "resumed backfill start preserves counters and recomputes total_count" do
      record1 =
        create(MigrationRun,
          migration_name: "Backfill Example",
          migration_timestamp: "20260101000001"
        )

      create(MigrationRun,
        migration_name: "Backfill Example",
        migration_timestamp: "20260101000002"
      )

      # Simulate a prior run that processed 1 record before failing
      Heron.update_run(record1, %{cursor: "backfilled"})

      create(MigrationRun,
        migration_name: "Backfill",
        migration_timestamp: TestMigrations.Backfill.__migration_timestamp__(),
        status: :failed,
        batches_processed: 1,
        records_processed: 1
      )

      assert {:ok, run} = Heron.start_migration(TestMigrations.Backfill)

      run = Heron.get_run(run.id)
      assert run.total_count == 1
      assert run.batches_processed == 1
      assert run.records_processed == 1
      assert run.status == :pending
    end

    test "returns :count_timeout when the backfill count query is canceled and marks the run :failed" do
      assert {:error, :count_timeout} =
               Heron.start_migration(Heron.Test.Migrations.BackfillRaiseQueryCanceled)

      assert %MigrationRun{status: :failed, error_message: message, completed_at: %DateTime{}} =
               Heron.TestRepo.get_by(MigrationRun,
                 migration_timestamp: Heron.Test.Migrations.BackfillRaiseQueryCanceled.__migration_timestamp__()
               )

      assert message =~ "Counting records before starting timed out"
    end

    test "rejects a concurrent start while the pre-start row is still :pending" do
      timestamp = Heron.Test.Migrations.BackfillRaiseQueryCanceled.__migration_timestamp__()

      {:ok, _pending_run} =
        Heron.create_run(%{
          migration_name: "BackfillRaiseQueryCanceled",
          migration_timestamp: timestamp,
          status: :pending
        })

      assert {:error, :already_running} =
               Heron.start_migration(Heron.Test.Migrations.BackfillRaiseQueryCanceled)
    end

    test "broadcasts a :migration_failed PubSub event when the pre-start count fails" do
      Heron.Events.subscribe_all()

      assert {:error, :count_timeout} =
               Heron.start_migration(Heron.Test.Migrations.BackfillRaiseQueryCanceled)

      timestamp = Heron.Test.Migrations.BackfillRaiseQueryCanceled.__migration_timestamp__()
      %{id: run_id} = Heron.latest_run_for_timestamp(timestamp)

      assert_receive {:migration_failed, ^run_id, %{error_message: message}}
      assert message =~ "Counting records before starting timed out"
    end

    test "stores metadata on the run" do
      assert {:ok, run} =
               Heron.start_migration(TestMigrations.MetadataScoped,
                 metadata: %{"target_name" => "targeted_record"}
               )

      run = Heron.get_run(run.id)
      assert run.metadata == %{"target_name" => "targeted_record"}
    end

    test "returns error when migration is skipped" do
      assert {:error, :skipped} = Heron.start_migration(TestMigrations.Skippable)
    end

    test "starts a migration that has no dependencies regardless of other migrations" do
      assert {:ok, _run} = Heron.start_migration(TestMigrations.Noop)
    end

    test "starts a migration once its dependency is :completed" do
      create(MigrationRun,
        migration_name: "DepRoot",
        migration_timestamp: TestMigrations.DepRoot.__migration_timestamp__(),
        status: :completed
      )

      assert {:ok, _run} = Heron.start_migration(TestMigrations.DepMiddle)
    end

    test "treats a skipped dependency as satisfied" do
      assert {:ok, _run} = Heron.start_migration(TestMigrations.DepSkippedParent)
    end

    test "returns {:dependencies_incomplete, names} when a dep has no run" do
      assert {:error, {:dependencies_incomplete, ["DepRoot"]}} =
               Heron.start_migration(TestMigrations.DepMiddle)
    end

    param_test "returns {:dependencies_incomplete, names} when the dep's run is unfinished",
               """
               | run_status |
               | ---------- |
               | :pending   |
               | :running   |
               | :failed    |
               | :stopped   |
               """,
               %{run_status: status} do
      create(MigrationRun,
        migration_name: "DepRoot",
        migration_timestamp: TestMigrations.DepRoot.__migration_timestamp__(),
        status: status
      )

      assert {:error, {:dependencies_incomplete, ["DepRoot"]}} =
               Heron.start_migration(TestMigrations.DepMiddle)
    end

    test "transitive deps: leaf is blocked until middle completes" do
      create(MigrationRun,
        migration_name: "DepRoot",
        migration_timestamp: TestMigrations.DepRoot.__migration_timestamp__(),
        status: :completed
      )

      assert {:error, {:dependencies_incomplete, ["DepMiddle"]}} =
               Heron.start_migration(TestMigrations.DepLeaf)

      create(MigrationRun,
        migration_name: "DepMiddle",
        migration_timestamp: TestMigrations.DepMiddle.__migration_timestamp__(),
        status: :completed
      )

      assert {:ok, _run} = Heron.start_migration(TestMigrations.DepLeaf)
    end

    test "returns {:unknown_dependencies, names} when a dep module is not compiled" do
      assert {:error, {:unknown_dependencies, ["NotARealMigration"]}} =
               Heron.start_migration(TestMigrations.DepUnknown)
    end

    test "returns {:invalid_dependencies, messages} when dependencies/0 returns a non-list" do
      assert {:error, {:invalid_dependencies, [message]}} =
               Heron.start_migration(TestMigrations.DepInvalidList)

      assert message =~ "DepInvalidList.dependencies/0 must return a list"
    end

    test "returns {:invalid_dependencies, messages} when dependencies/0 returns a non-module entry" do
      assert {:error, {:invalid_dependencies, [message]}} =
               Heron.start_migration(TestMigrations.DepInvalidEntry)

      assert message =~ ~S(Dependency "not_a_module" must be a module atom)
    end
  end

  describe "begin_migration/2" do
    test "inserts a :pending row with total_count: nil and does not enqueue the Oban job" do
      assert {:ok, run} = Heron.begin_migration(TestMigrations.Noop)

      assert run.status == :pending
      assert is_nil(run.total_count)

      refute_enqueued(worker: RunMigration, args: %{"run_id" => run.id})
    end

    test "returns :already_running when a :pending run for the same timestamp exists" do
      timestamp = TestMigrations.Noop.__migration_timestamp__()

      {:ok, _existing} =
        Heron.create_run(%{
          migration_name: "Noop",
          migration_timestamp: timestamp,
          status: :pending
        })

      assert {:error, :already_running} = Heron.begin_migration(TestMigrations.Noop)
    end

    test "deletes stale :preview_failed rows for the same timestamp on success" do
      timestamp = TestMigrations.Noop.__migration_timestamp__()

      {:ok, stale} =
        Heron.create_run(%{
          migration_name: "Noop",
          migration_timestamp: timestamp,
          status: :preview_failed,
          error_message: "Previous preview failed"
        })

      assert {:ok, _run} = Heron.begin_migration(TestMigrations.Noop)

      refute Heron.TestRepo.get(MigrationRun, stale.id)
    end

    test "returns :already_completed when the latest run is :completed and the migration is not rerunnable" do
      completed_run(TestMigrations.Noop)

      assert {:error, :already_completed} = Heron.begin_migration(TestMigrations.Noop)
    end

    test "starts a fresh run when the latest run is :completed and the migration is rerunnable" do
      completed_run(TestMigrations.Rerunnable, cursor: "999", batches_processed: 7, records_processed: 700)

      assert {:ok, run} = Heron.begin_migration(TestMigrations.Rerunnable)

      assert run.status == :pending
      assert is_nil(run.cursor)
      assert run.batches_processed == 0
      assert run.records_processed == 0
    end

    test "returns :already_running for a rerunnable migration with an active run" do
      timestamp = TestMigrations.Rerunnable.__migration_timestamp__()

      {:ok, _active} =
        Heron.create_run(%{
          migration_name: "Rerunnable",
          migration_timestamp: timestamp,
          status: :running
        })

      assert {:error, :already_running} = Heron.begin_migration(TestMigrations.Rerunnable)
    end
  end

  describe "begin_migration/2 with direction: :reverse" do
    test "persists direction: :reverse after a completed forward run" do
      completed_run(TestMigrations.Reversible)

      assert {:ok, run} = Heron.begin_migration(TestMigrations.Reversible, direction: :reverse)

      assert run.direction == :reverse
      assert run.status == :pending
    end

    test "returns :not_reversible for a migration without reverse callbacks" do
      completed_run(TestMigrations.Noop)

      assert {:error, :not_reversible} = Heron.begin_migration(TestMigrations.Noop, direction: :reverse)
    end

    test "returns :not_completed when there is no forward run to revert" do
      assert {:error, :not_completed} = Heron.begin_migration(TestMigrations.Reversible, direction: :reverse)
    end

    param_test "allows reverting an unfinished forward run (undo partial progress)",
               """
               | run_status |
               | ---------- |
               | :stopped   |
               | :failed    |
               """,
               %{run_status: status} do
      create(MigrationRun,
        status: status,
        direction: :forward,
        migration_timestamp: TestMigrations.Reversible.__migration_timestamp__()
      )

      assert {:ok, run} = Heron.begin_migration(TestMigrations.Reversible, direction: :reverse)
      assert run.direction == :reverse
      assert run.status == :pending
    end

    test "still refuses to revert a running or pending forward run" do
      create(MigrationRun,
        status: :running,
        direction: :forward,
        migration_timestamp: TestMigrations.Reversible.__migration_timestamp__()
      )

      assert {:error, :already_running} =
               Heron.begin_migration(TestMigrations.Reversible, direction: :reverse)
    end

    test "returns :already_reverted when the latest run is a completed reverse run" do
      completed_run(TestMigrations.Reversible, direction: :reverse)

      assert {:error, :already_reverted} =
               Heron.begin_migration(TestMigrations.Reversible, direction: :reverse)
    end

    test "blocks the revert while a dependent still has a completed forward run" do
      completed_run(TestMigrations.ReversibleParent)
      completed_run(TestMigrations.ReversibleChild)

      assert {:error, {:dependents_not_reverted, ["ReversibleChild"]}} =
               Heron.begin_migration(TestMigrations.ReversibleParent, direction: :reverse)
    end

    test "allows the revert once the dependent has been reverted" do
      completed_run(TestMigrations.ReversibleParent)
      completed_run(TestMigrations.ReversibleChild, direction: :reverse)

      assert {:ok, run} = Heron.begin_migration(TestMigrations.ReversibleParent, direction: :reverse)
      assert run.direction == :reverse
    end

    test "allows the revert when the dependent was never run" do
      completed_run(TestMigrations.ReversibleParent)

      assert {:ok, run} = Heron.begin_migration(TestMigrations.ReversibleParent, direction: :reverse)
      assert run.direction == :reverse
    end

    test "an applied non-reversible dependent refuses the revert unless it's allowed explicitly" do
      completed_run(TestMigrations.ReversibleParent)
      completed_run(TestMigrations.NonReversibleChild)

      assert {:error, {:dependents_not_reversible, ["NonReversibleChild"]}} =
               Heron.begin_migration(TestMigrations.ReversibleParent, direction: :reverse)

      assert {:ok, %MigrationRun{direction: :reverse}} =
               Heron.begin_migration(TestMigrations.ReversibleParent,
                 direction: :reverse,
                 allow_irreversible_dependents: true
               )
    end

    test "a skipped dependent that's still running blocks the revert" do
      completed_run(TestMigrations.ReversibleParent)

      create(MigrationRun,
        migration_name: "SkippedChild",
        migration_timestamp: TestMigrations.SkippedChild.__migration_timestamp__(),
        status: :running
      )

      assert {:error, {:dependents_not_reverted, ["SkippedChild"]}} =
               Heron.begin_migration(TestMigrations.ReversibleParent, direction: :reverse)
    end

    param_test "a non-reversible dependent that's working blocks the revert even when it's allowed",
               """
               | run_status |
               | ---------- |
               | :pending   |
               | :running   |
               """,
               %{run_status: status} do
      completed_run(TestMigrations.ReversibleParent)

      create(MigrationRun,
        migration_name: "NonReversibleChild",
        migration_timestamp: TestMigrations.NonReversibleChild.__migration_timestamp__(),
        status: status
      )

      assert {:error, {:dependents_not_reverted, ["NonReversibleChild"]}} =
               Heron.begin_migration(TestMigrations.ReversibleParent,
                 direction: :reverse,
                 allow_irreversible_dependents: true
               )
    end

    test "names only the reversible unreverted dependent when blocking" do
      completed_run(TestMigrations.ReversibleParent)
      completed_run(TestMigrations.ReversibleChild)
      completed_run(TestMigrations.NonReversibleChild)

      assert {:error, {:dependents_not_reverted, ["ReversibleChild"]}} =
               Heron.begin_migration(TestMigrations.ReversibleParent, direction: :reverse)
    end

    param_test "blocks the revert while a dependent's reverse run is unfinished (partially reverted)",
               """
               | run_status |
               | ---------- |
               | :pending   |
               | :running   |
               | :failed    |
               | :stopped   |
               """,
               %{run_status: status} do
      completed_run(TestMigrations.ReversibleParent)

      create(MigrationRun,
        status: status,
        direction: :reverse,
        migration_timestamp: TestMigrations.ReversibleChild.__migration_timestamp__()
      )

      assert {:error, {:dependents_not_reverted, ["ReversibleChild"]}} =
               Heron.begin_migration(TestMigrations.ReversibleParent, direction: :reverse)
    end
  end

  describe "begin_migration/2 with dependents this node doesn't know" do
    defp unknown_dependent_run(direction, status) do
      create(MigrationRun,
        migration_name: "NewerChild",
        migration_timestamp: "29990101000000",
        direction: direction,
        status: status,
        dependency_timestamps:
          if(direction == :forward, do: [TestMigrations.ReversibleParent.__migration_timestamp__()], else: [])
      )
    end

    test "a forward start records the timestamps of its dependencies" do
      completed_run(TestMigrations.ReversibleParent)

      assert {:ok, run} = Heron.begin_migration(TestMigrations.ReversibleChild)

      assert run.dependency_timestamps == [TestMigrations.ReversibleParent.__migration_timestamp__()]
    end

    test "blocks the revert while a migration missing from this node's code applied on top of it" do
      completed_run(TestMigrations.ReversibleParent)
      unknown_dependent_run(:forward, :completed)

      assert {:error, {:dependents_not_reverted, ["NewerChild"]}} =
               Heron.begin_migration(TestMigrations.ReversibleParent, direction: :reverse)
    end

    test "allows the revert once that migration's latest run is a completed revert" do
      completed_run(TestMigrations.ReversibleParent)
      unknown_dependent_run(:forward, :completed)
      unknown_dependent_run(:reverse, :completed)

      assert {:ok, %MigrationRun{direction: :reverse}} =
               Heron.begin_migration(TestMigrations.ReversibleParent, direction: :reverse)
    end
  end

  describe "begin_migration/2 re-applying after a revert" do
    test "a forward start is allowed after a completed reverse run" do
      completed_run(TestMigrations.Reversible, direction: :reverse)

      assert {:ok, run} = Heron.begin_migration(TestMigrations.Reversible)
      assert run.direction == :forward
      assert run.status == :pending
    end

    test "the re-applied forward run starts fresh, not resumed from the reverse cursor" do
      completed_run(TestMigrations.Reversible,
        direction: :reverse,
        cursor: "999",
        batches_processed: 5,
        records_processed: 500
      )

      assert {:ok, run} = Heron.begin_migration(TestMigrations.Reversible)
      assert is_nil(run.cursor)
      assert run.batches_processed == 0
      assert run.records_processed == 0
    end

    test "a completed forward run still blocks a forward start" do
      completed_run(TestMigrations.Reversible, direction: :forward)

      assert {:error, :already_completed} = Heron.begin_migration(TestMigrations.Reversible)
    end
  end

  describe "begin_migration/2 dependency satisfaction" do
    test "a completed forward dependency satisfies a forward start" do
      completed_run(TestMigrations.DepRoot)

      assert {:ok, _run} = Heron.begin_migration(TestMigrations.DepMiddle)
    end

    test "a reverted dependency no longer satisfies a forward start" do
      completed_run(TestMigrations.DepRoot, direction: :reverse)

      assert {:error, {:dependencies_incomplete, ["DepRoot"]}} =
               Heron.begin_migration(TestMigrations.DepMiddle)
    end
  end

  describe "rerunnable?/0" do
    test "defaults to false" do
      refute TestMigrations.Noop.rerunnable?()
    end

    test "is true when the :rerunnable? opt is set" do
      assert TestMigrations.Rerunnable.rerunnable?()
    end
  end

  describe "finalize_run/3" do
    test "populates total_count and enqueues the Oban run job on success" do
      {:ok, run} = Heron.begin_migration(TestMigrations.Backfill)

      assert {:ok, finalized} = Heron.finalize_run(run, TestMigrations.Backfill)

      finalized = Heron.get_run(finalized.id)
      assert is_integer(finalized.total_count)

      assert_enqueued(worker: RunMigration, args: %{"run_id" => run.id})
    end

    test "stamps records_baseline at zero for a fresh run" do
      {:ok, run} = Heron.begin_migration(TestMigrations.Backfill)

      assert {:ok, finalized} = Heron.finalize_run(run, TestMigrations.Backfill)

      assert Heron.get_run(finalized.id).records_baseline == 0
    end

    test "stamps records_baseline with the counters carried over from a resumed run" do
      module = TestMigrations.Backfill

      {:ok, _previous} =
        Heron.create_run(%{
          migration_name: "Backfill",
          migration_timestamp: module.__migration_timestamp__(),
          status: :failed,
          records_processed: 7,
          batches_processed: 7
        })

      {:ok, run} = Heron.begin_migration(module)
      assert run.records_processed == 7

      assert {:ok, finalized} = Heron.finalize_run(run, module)

      assert Heron.get_run(finalized.id).records_baseline == 7
    end

    test "leaves total_count nil and enqueues when pre_start_count? is false" do
      module = TestMigrations.BackfillWithoutPreStartCount
      {:ok, run} = Heron.begin_migration(module)

      assert {:ok, finalized} = Heron.finalize_run(run, module)

      finalized = Heron.get_run(finalized.id)
      assert finalized.total_count == nil
      assert finalized.status == :pending
      assert %DateTime{} = finalized.finalized_at

      assert_enqueued(worker: RunMigration, args: %{"run_id" => run.id})
    end

    test "flips the row to :failed and broadcasts :migration_failed when the count cancels" do
      module = Heron.Test.Migrations.BackfillRaiseQueryCanceled
      {:ok, run} = Heron.begin_migration(module)

      Heron.Events.subscribe_all()

      assert {:error, :count_timeout} = Heron.finalize_run(run, module)

      reloaded = Heron.get_run(run.id)
      assert reloaded.status == :failed
      assert reloaded.error_message =~ "Counting records before starting timed out"

      run_id = run.id
      assert_receive {:migration_failed, ^run_id, %{error_message: message}}
      assert message =~ "Counting records before starting timed out"
    end

    test "does not re-finalize or re-enqueue a run that was already finalized" do
      {:ok, run} = Heron.begin_migration(TestMigrations.Backfill)
      {:ok, finalized} = Heron.finalize_run(run, TestMigrations.Backfill)

      assert {:cancel, :already_finalized} = Heron.finalize_run(run, TestMigrations.Backfill)

      assert Heron.get_run(run.id).finalized_at == finalized.finalized_at
      assert [_job] = all_enqueued(worker: RunMigration, args: %{"run_id" => run.id})
    end

    test "a losing finalizer does not fail a run that was already claimed" do
      {:ok, run} = Heron.begin_migration(TestMigrations.Backfill)
      {:ok, claimed} = Heron.finalize_run(run, TestMigrations.Backfill)

      Heron.mark_finalize_failed(run, :count_timeout)

      reloaded = Heron.get_run(run.id)
      assert reloaded.status == :pending
      assert reloaded.finalized_at == claimed.finalized_at
      assert [_job] = all_enqueued(worker: RunMigration, args: %{"run_id" => run.id})
    end

    test "returns {:cancel, :stopped} and does not enqueue when row was stopped during count" do
      {:ok, run} = Heron.begin_migration(TestMigrations.Backfill)

      # Simulate concurrent Stop click between begin and finalize.
      Heron.stop_run(run)

      assert {:cancel, :stopped} = Heron.finalize_run(run, TestMigrations.Backfill)

      refute_enqueued(worker: RunMigration, args: %{"run_id" => run.id})
    end

    test "marks :failed and returns {:start_failed, _} when total_count/0 raises during finalize" do
      module = Heron.Test.Migrations.ErrorOnStart
      {:ok, run} = Heron.begin_migration(module)

      assert {:error, {:start_failed, message}} = Heron.finalize_run(run, module)
      assert message =~ "deliberate total_count failure"

      reloaded = Heron.get_run(run.id)
      assert reloaded.status == :failed
      assert reloaded.error_message =~ "Failed to start migration"
    end

    test "marks :failed with {:start_failed, _} when query/1 throws during finalize" do
      module = Heron.Test.Migrations.BackfillThrow
      {:ok, run} = Heron.begin_migration(module)

      assert {:error, {:start_failed, message}} = Heron.finalize_run(run, module)
      assert message =~ "throw"

      assert %MigrationRun{status: :failed, error_message: msg} = Heron.get_run(run.id)
      assert msg =~ "Failed to start migration"
    end
  end

  describe "mark_finalize_failed/2" do
    test "flips a :pending row to :failed and broadcasts" do
      {:ok, run} = Heron.begin_migration(TestMigrations.Noop)

      Heron.Events.subscribe_all()

      assert :ok = Heron.mark_finalize_failed(run, :count_timeout)

      assert %MigrationRun{status: :failed} = Heron.get_run(run.id)
      run_id = run.id
      assert_receive {:migration_failed, ^run_id, _data}
    end

    test "formats the enqueue failure reason into the run's error_message" do
      {:ok, run} = Heron.begin_migration(TestMigrations.Noop)

      assert :ok = Heron.mark_finalize_failed(run, {:enqueue_failed, :boom})

      reloaded = Heron.get_run(run.id)
      assert reloaded.status == :failed
      assert reloaded.error_message =~ "Failed to enqueue the migration job"
    end

    test "is a no-op on a non-:pending row" do
      {:ok, run} =
        Heron.create_run(%{
          migration_name: "Noop",
          migration_timestamp: "29990101000099",
          status: :completed
        })

      assert :ok = Heron.mark_finalize_failed(run, :count_timeout)
      assert %MigrationRun{status: :completed} = Heron.get_run(run.id)
    end

    test "is a no-op when the run does not exist" do
      assert :ok = Heron.mark_finalize_failed(%MigrationRun{id: "dm_run_nonexistent"}, :count_timeout)
    end

    test "does not overwrite a row that was stopped concurrently" do
      {:ok, run} = Heron.begin_migration(TestMigrations.Noop)
      {:ok, _stopped} = Heron.stop_run(run)

      Heron.Events.subscribe_all()

      assert :ok = Heron.mark_finalize_failed(run, :count_timeout)

      assert %MigrationRun{status: :stopped} = Heron.get_run(run.id)
      run_id = run.id
      refute_receive {:migration_failed, ^run_id, _data}, 100
    end
  end

  describe "enqueue_finalize/1" do
    test "enqueues a FinalizeRun job for the given run" do
      {:ok, run} = Heron.begin_migration(TestMigrations.Noop)

      assert {:ok, _job} = Heron.enqueue_finalize(run)

      assert_enqueued(
        worker: FinalizeRun,
        args: %{"run_id" => run.id}
      )
    end
  end

  describe "mark_run_running/1" do
    test "flips a pending run to running and stamps started_at" do
      run = create(MigrationRun, status: :pending)

      assert {:ok, started} = Heron.mark_run_running(run)
      assert started.status == :running
      assert %DateTime{} = started.started_at
    end

    test "reports :already_running without restamping started_at" do
      run = create(MigrationRun, status: :pending)
      {:ok, started} = Heron.mark_run_running(run)

      assert {:already_running, current} = Heron.mark_run_running(run)
      assert current.started_at == started.started_at
    end

    test "reports the terminal row and leaves it alone when stopped" do
      run = create(MigrationRun, status: :pending)
      {:ok, _stopped} = Heron.stop_run(run)

      assert {:terminal, terminal} = Heron.mark_run_running(run)
      assert terminal.status == :stopped

      assert Heron.get_run(run.id).status == :stopped
    end

    test "refuses a run another job now owns, returning the current row" do
      run = create(MigrationRun, status: :pending, oban_job_id: 2)

      assert {:terminal, current} = Heron.mark_run_running(%{run | oban_job_id: 1})
      assert %MigrationRun{status: :pending, oban_job_id: 2} = current
      assert Heron.get_run(run.id).status == :pending
    end

    test "returns {:error, :not_found} for a run that does not exist" do
      assert {:error, :not_found} = Heron.mark_run_running(%MigrationRun{id: -1})
    end
  end

  describe "stop_run/1" do
    test "marks a running run stopped" do
      run = create(MigrationRun, status: :running)

      assert {:ok, stopped} = Heron.stop_run(run)
      assert stopped.status == :stopped
      assert stopped.completed_at
    end

    test "cancels jobs enqueued after the run was already stopped" do
      run = create(MigrationRun, status: :running)
      {:ok, _} = Heron.stop_run(run)

      {:ok, job} = Oban.insert(RunMigration.new(%{run_id: run.id}))

      assert {:ok, stopped} = Heron.stop_run(run)
      assert stopped.status == :stopped
      assert Repo.reload!(job).state == "cancelled"
    end

    test "returns :not_stoppable for an already terminal run" do
      run = create(MigrationRun, status: :completed)

      assert {:error, :not_stoppable} = Heron.stop_run(run)
    end

    test "cancels the run's enqueued RunMigration job" do
      run = create(MigrationRun, status: :running)

      {:ok, job} = Oban.insert(RunMigration.new(%{run_id: run.id}))

      assert {:ok, _stopped} = Heron.stop_run(run)

      assert Repo.reload!(job).state == "cancelled"
    end

    test "cancels the run's executing RunMigration job" do
      run = create(MigrationRun, status: :running)

      {:ok, job} = Oban.insert(RunMigration.new(%{run_id: run.id}))

      {1, _} =
        from(j in Oban.Job, where: j.id == ^job.id)
        |> Repo.update_all(
          set: [state: "executing", attempted_at: DateTime.utc_now(), attempted_by: ["node", Ecto.UUID.generate()]]
        )

      assert {:ok, _stopped} = Heron.stop_run(run)

      assert Repo.reload!(job).state == "cancelled"
    end

    test "cancels the run's enqueued FinalizeRun job" do
      run = create(MigrationRun, status: :pending)

      {:ok, job} = Oban.insert(FinalizeRun.new(%{run_id: run.id}))

      assert {:ok, _stopped} = Heron.stop_run(run)

      assert Repo.reload!(job).state == "cancelled"
    end

    test "leaves another run's jobs alone" do
      run = create(MigrationRun, status: :running)
      other = create(MigrationRun, status: :running, migration_timestamp: "20260303120001")

      {:ok, other_job} = Oban.insert(RunMigration.new(%{run_id: other.id}))

      assert {:ok, _stopped} = Heron.stop_run(run)

      assert Repo.reload!(other_job).state == "available"
    end

    test "stops the run when no backend is tagged" do
      run = create(MigrationRun, status: :running)

      assert {:ok, _stopped} = Heron.stop_run(run)
      assert Heron.get_run(run.id).status == :stopped
    end
  end

  describe "update_active_run/2" do
    test "applies the update while the run is still running" do
      run = create(MigrationRun, status: :running)

      assert {:ok, updated} = Heron.update_active_run(run, %{batches_processed: 3})
      assert updated.batches_processed == 3
    end

    test "refuses to reinstate a stale status over a committed stop" do
      run = create(MigrationRun, status: :running)
      {:ok, _} = Heron.stop_run(run)

      assert {:terminal, current} =
               Heron.update_active_run(run, %{status: :completed, completed_at: DateTime.utc_now()})

      assert current.status == :stopped
      assert Heron.get_run(run.id).status == :stopped
    end

    test "returns the invalid changeset and leaves the row untouched" do
      run = create(MigrationRun, status: :running, batches_processed: 2)

      assert {:error, %Ecto.Changeset{valid?: false} = changeset} =
               Heron.update_active_run(run, %{batches_processed: -1})

      assert %{batches_processed: _} = errors_on(changeset)
      assert Heron.get_run(run.id).batches_processed == 2
    end
  end

  describe "active?/1" do
    test "is true while running and false once stopped" do
      run = create(MigrationRun, status: :running)
      assert Heron.active?(run)

      {:ok, _} = Heron.stop_run(run)
      refute Heron.active?(run)
    end
  end

  describe "any_active?/0" do
    test "is false when no run is running or pending" do
      create(MigrationRun, status: :completed)
      create(MigrationRun, status: :failed)

      refute Heron.any_active?()
    end

    test "is true when a run is pending or running" do
      create(MigrationRun, status: :pending)
      assert Heron.any_active?()
    end

    test "is true for a running run even alongside terminal ones" do
      create(MigrationRun, status: :completed)
      create(MigrationRun, status: :running)

      assert Heron.any_active?()
    end
  end

  describe "list_migrations/0" do
    test "populates the :dependencies field on each row" do
      migration =
        Heron.list_migrations()
        |> Enum.find(&(&1.module == Heron.Test.Migrations.Example))

      assert migration.dependencies == []
    end

    test "puts each migration's owner on its row" do
      rows = Map.new(Heron.list_migrations(), &{&1.module, &1.owner})

      assert rows[Heron.Test.Migrations.Example] == "someone"
      assert rows[Heron.Test.Fixtures.Noop] == nil
    end

    test "populates a boolean :rerunnable field on each row" do
      assert Enum.all?(Heron.list_migrations(), &is_boolean(&1.rerunnable))
    end

    test "reflects a migration's :rerunnable? opt on its row" do
      migration =
        Heron.list_migrations()
        |> Enum.find(&(&1.module == Heron.Test.Migrations.Example))

      assert migration.rerunnable == Heron.Test.Migrations.Example.rerunnable?()
    end

    test "a completed forward run is not startable" do
      ts = Heron.Test.Migrations.Example.__migration_timestamp__()
      create(MigrationRun, status: :completed, direction: :forward, migration_timestamp: ts)

      migration = example_row()

      refute migration.startable
    end

    test "a completed reverse run is startable again (re-apply forward)" do
      ts = Heron.Test.Migrations.Example.__migration_timestamp__()
      create(MigrationRun, status: :completed, direction: :reverse, migration_timestamp: ts)

      migration = example_row()

      assert migration.startable
    end
  end

  defp example_row do
    Heron.list_migrations()
    |> Enum.find(&(&1.module == Heron.Test.Migrations.Example))
  end

  describe "get_migration/1" do
    test "returns the enriched row for a registered timestamp" do
      ts = Heron.Test.Migrations.Example.__migration_timestamp__()
      create(MigrationRun, status: :completed, direction: :forward, migration_timestamp: ts)

      assert Heron.get_migration(ts) == example_row()
    end

    test "returns nil for an unregistered timestamp" do
      refute Heron.get_migration("99999999999999")
    end

    test "queries only the requested migration and its dependencies" do
      migrations = Heron.list_migrations()

      %{timestamp: ts, dependencies: [%{timestamp: dependency_ts} | _rest]} =
        Enum.find(migrations, &(&1.dependencies != []))

      bound = capture_query_timestamps(fn -> Heron.get_migration(ts) end)

      assert ts in bound
      assert dependency_ts in bound
      assert length(bound) < length(migrations)
    end
  end

  defp capture_query_timestamps(fun) do
    test_pid = self()
    handler_id = {__MODULE__, test_pid, System.unique_integer([:positive])}

    :telemetry.attach(
      handler_id,
      [:heron, :test_repo, :query],
      fn _event, _measurements, metadata, _config ->
        if test_pid in [self() | Process.get(:"$ancestors", [])] and
             String.contains?(metadata.query || "", "migration_timestamp") do
          send(test_pid, {:query_params, List.flatten(metadata.params)})
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    fun.()

    collect_query_timestamps([])
  end

  defp collect_query_timestamps(acc) do
    receive do
      {:query_params, params} ->
        params
        |> Enum.filter(&(is_binary(&1) and Regex.match?(~r/^\d{14}$/, &1)))
        |> Kernel.++(acc)
        |> collect_query_timestamps()
    after
      0 -> Enum.uniq(acc)
    end
  end

  describe "list_log_entries/1" do
    test "returns log entries for a run in chronological order" do
      run = create(MigrationRun)

      e1 =
        create(LogEntry,
          run_id: run.id,
          message: "first",
          inserted_at: DateTime.add(DateTime.utc_now(), -3600)
        )

      {:ok, e2} = Heron.log(run, :warning, "second")

      entries = Heron.list_log_entries(run)
      assert length(entries) == 2
      assert Enum.map(entries, & &1.id) == [e1.id, e2.id]
    end

    test "does not return entries from other runs" do
      run1 = create(MigrationRun)
      run2 = create(MigrationRun, migration_timestamp: "20260302000000")

      {:ok, _} = Heron.log(run1, :info, "run1 entry")
      {:ok, _} = Heron.log(run2, :info, "run2 entry")

      entries = Heron.list_log_entries(run1)
      assert length(entries) == 1
      assert hd(entries).message == "run1 entry"
    end
  end

  describe "applied?/1 and bucket_state/1" do
    test "a completed forward run is applied (completed bucket)" do
      mig = %{
        strategy: :cursor,
        skipped: false,
        latest_run: %MigrationRun{status: :completed, direction: :forward}
      }

      assert Heron.applied?(mig)
      assert Heron.bucket_state(mig) == :completed
    end

    test "a reverted run (completed + reverse) is not applied (incomplete bucket)" do
      mig = %{
        strategy: :cursor,
        skipped: false,
        latest_run: %MigrationRun{status: :completed, direction: :reverse}
      }

      refute Heron.applied?(mig)
      assert Heron.bucket_state(mig) == :incomplete
    end

    test "a skipped migration is applied" do
      assert Heron.applied?(%{skipped: true})
    end
  end

  defp completed_run(module, attrs \\ []) do
    {:ok, run} =
      attrs
      |> Map.new()
      |> Map.merge(%{
        migration_name: module |> Module.split() |> List.last(),
        migration_timestamp: module.__migration_timestamp__(),
        status: :completed
      })
      |> Heron.create_run()

    run
  end
end

defmodule HeronReversibleTableTest do
  # Not async: creates/drops datamigration_reversible_records, a fixed table
  # name also used by Heron.RunnerReversibleTableTest. Shared DDL
  # can't run concurrently.
  use Heron.DataCase, async: false

  alias Heron.Test.Fixtures, as: TestMigrations

  setup do
    Heron.TestRepo.query!("DROP TABLE IF EXISTS datamigration_reversible_records")

    Heron.TestRepo.query!("""
    CREATE TABLE datamigration_reversible_records (
      id integer PRIMARY KEY,
      processed boolean NOT NULL DEFAULT false
    )
    """)

    Heron.TestRepo.query!("""
    INSERT INTO datamigration_reversible_records (id, processed)
    VALUES (1, true), (2, true), (3, false)
    """)

    :ok
  end

  test "dry_run previews the reverse_query when direction is :reverse" do
    assert {:ok, result} = Heron.dry_run(TestMigrations.Reversible, direction: :reverse)

    assert result.total_count == 2
    assert result.sample_count == 2
  end
end
