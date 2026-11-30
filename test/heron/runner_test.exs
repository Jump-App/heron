defmodule Heron.RunnerTest do
  # Uses fixed temp table names for DDL-based migration tests.
  use Heron.DataCase, async: true

  import Ecto.Query

  alias Heron.Runner
  alias Heron.Test.Fixtures, as: TestMigrations
  alias Heron.TestRepo, as: Repo

  setup do
    Repo.query!("DROP TABLE IF EXISTS datamigration_integer_cursor_records")
    Repo.query!("DROP TABLE IF EXISTS datamigration_after_run_cleanup_records")
    Repo.query!("DROP TABLE IF EXISTS datamigration_cursor_resume_cleanup_records")

    :ok
  end

  defp create_run(module, opts \\ []) do
    name = module |> Module.split() |> List.last()
    timestamp = module.__migration_timestamp__()

    {:ok, run} =
      Heron.create_run(%{
        migration_name: name,
        migration_timestamp: timestamp,
        direction: Keyword.get(opts, :direction, :forward)
      })

    run
  end

  defp drain(module, run) do
    case Runner.execute_batch(module, run) do
      {:continue, run, _batch_ids} -> drain(module, run)
      other -> other
    end
  end

  defp collect_events(module, run) do
    events = :ets.new(:events, [:bag, :public])

    on_event = fn event ->
      :ets.insert(events, {event})
    end

    result = Runner.run(module, run, on_event)
    collected = :ets.tab2list(events) |> Enum.map(fn {e} -> e end)
    :ets.delete(events)
    {result, collected}
  end

  describe "run/3 with empty query" do
    test "completes immediately and fires started + completed events" do
      run = create_run(TestMigrations.Noop)
      {result, events} = collect_events(TestMigrations.Noop, run)

      assert result == :ok
      assert Enum.any?(events, &match?({:started, _}, &1))
      assert Enum.any?(events, &match?({:completed, _}, &1))
      refute Enum.any?(events, &match?({:batch, _}, &1))

      run = Heron.get_run(run.id)
      assert run.status == :completed
      assert run.records_processed == 0
    end
  end

  describe "run/3 with batches" do
    setup do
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

    test "processes all batches via cursor-based pagination" do
      run = create_run(TestMigrations.Batch)
      {result, events} = collect_events(TestMigrations.Batch, run)

      assert result == :ok
      assert Enum.any?(events, &match?({:started, _}, &1))
      assert Enum.any?(events, &match?({:completed, _}, &1))

      batch_events = Enum.filter(events, &match?({:batch, _}, &1))
      assert length(batch_events) == 2

      run = Heron.get_run(run.id)
      assert run.status == :completed
      assert run.batches_processed == 2
      assert run.records_processed == 2
    end
  end

  describe "run/3 with consuming migration" do
    setup do
      {:ok, _} =
        Heron.create_run(%{
          migration_name: "consuming_test_record",
          migration_timestamp: "10000000000001"
        })

      {:ok, _} =
        Heron.create_run(%{
          migration_name: "consuming_test_record",
          migration_timestamp: "10000000000002"
        })

      :ok
    end

    test "processes all batches to completion" do
      run = create_run(TestMigrations.Consuming)
      {result, events} = collect_events(TestMigrations.Consuming, run)

      assert result == :ok
      assert Enum.any?(events, &match?({:started, _}, &1))
      assert Enum.any?(events, &match?({:completed, _}, &1))

      batch_events = Enum.filter(events, &match?({:batch, _}, &1))
      assert length(batch_events) == 2

      run = Heron.get_run(run.id)
      assert run.status == :completed
      assert run.records_processed == 2
      assert run.batches_processed == 2
    end
  end

  describe "run/3 with skip" do
    test "fires skipped event without processing" do
      run = create_run(TestMigrations.Skippable)
      {result, events} = collect_events(TestMigrations.Skippable, run)

      assert result == :ok
      assert Enum.any?(events, &match?({:skipped, _}, &1))
      refute Enum.any?(events, &match?({:started, _}, &1))

      run = Heron.get_run(run.id)
      assert run.status == :completed
    end
  end

  describe "run/3 with failure" do
    setup do
      {:ok, record} =
        Heron.create_run(%{
          migration_name: "failing_test_record",
          migration_timestamp: "10000000000004"
        })

      %{failing_record: record}
    end

    test "fires failed event and returns error" do
      run = create_run(TestMigrations.Failing)
      {result, events} = collect_events(TestMigrations.Failing, run)

      assert {:error, _} = result
      assert Enum.any?(events, &match?({:failed, _, _}, &1))

      run = Heron.get_run(run.id)
      assert run.status == :failed
    end

    test "records a classification of the failure beside the message" do
      run = create_run(TestMigrations.Failing)
      collect_events(TestMigrations.Failing, run)

      run = Heron.get_run(run.id)

      assert run.error_message =~ "something broke"
      assert %{"kind" => "string"} = run.error
      refute run.error |> inspect() |> String.contains?("something broke")
    end
  end

  describe "run/3 with before_run failure" do
    test "fires failed event and returns error" do
      run = create_run(TestMigrations.BeforeRunFailing)
      {result, events} = collect_events(TestMigrations.BeforeRunFailing, run)

      assert {:error, "before_run failed: \"setup blew up\""} = result
      assert Enum.any?(events, &match?({:failed, _, "before_run failed: \"setup blew up\""}, &1))

      run = Heron.get_run(run.id)
      assert run.status == :failed
      assert run.error_message == "before_run failed: \"setup blew up\""
    end

    test "persists and broadcasts failures when before_run raises" do
      run = create_run(TestMigrations.BeforeRunRaising)
      {result, events} = collect_events(TestMigrations.BeforeRunRaising, run)

      assert {:error, "before_run failed: \"raised Elixir.RuntimeError: before run crashed\""} = result

      assert Enum.any?(events, fn
               {:failed, %{status: :failed}, "before_run failed: \"raised Elixir.RuntimeError: before run crashed\""} ->
                 true

               _ ->
                 false
             end)

      run = Heron.get_run(run.id)
      assert run.status == :failed
      assert run.error_message == "before_run failed: \"raised Elixir.RuntimeError: before run crashed\""
    end
  end

  describe "maybe_before_run/3" do
    test "runs the hook and stamps before_run_completed_at on success" do
      run = create_run(TestMigrations.BeforeRunResumeFailing)

      assert {:ok, _run} = Runner.maybe_before_run(TestMigrations.BeforeRunResumeFailing, run)
      assert %DateTime{} = Heron.get_run(run.id).before_run_completed_at
    end

    test "skips the hook once before_run_completed_at is stamped" do
      run = create_run(TestMigrations.BeforeRunRaising)
      {:ok, stamped} = Heron.update_run(run, %{before_run_completed_at: DateTime.utc_now()})

      assert {:ok, _run} = Runner.maybe_before_run(TestMigrations.BeforeRunRaising, stamped)
    end

    test "re-runs the hook on a :running run that never stamped (orphan recovery)" do
      run = create_run(TestMigrations.BeforeRunRaising)
      {:ok, running} = Heron.update_run(run, %{status: :running, before_run_completed_at: nil})

      assert {:error, "raised" <> _} = Runner.maybe_before_run(TestMigrations.BeforeRunRaising, running)
    end

    test "re-runs the hook with resume set on an unstamped run that already processed batches" do
      run = create_run(TestMigrations.BeforeRunResumeFailing)

      {:ok, progressed} =
        Heron.update_run(run, %{status: :running, before_run_completed_at: nil, batches_processed: 1})

      assert {:error, "resume setup blew up"} =
               Runner.maybe_before_run(TestMigrations.BeforeRunResumeFailing, progressed)
    end
  end

  describe "a cursor Heron didn't write" do
    test "fails the run instead of reading it as an id" do
      {:ok, run} =
        Heron.create_run(%{
          migration_name: "Noop",
          migration_timestamp: TestMigrations.Noop.__migration_timestamp__(),
          cursor: "abc"
        })

      {:ok, run} = Runner.mark_running(run)

      assert {:error, message} = Runner.run(TestMigrations.Noop, run)
      assert message =~ ~s(the run's cursor "abc" isn't one Heron wrote)
    end
  end

  describe "run/3 with cursor-based (non-consuming) migration" do
    setup do
      {:ok, _} =
        Heron.create_run(%{
          migration_name: "cursor_test_record",
          migration_timestamp: "10000000000001"
        })

      {:ok, _} =
        Heron.create_run(%{
          migration_name: "cursor_test_record",
          migration_timestamp: "10000000000002"
        })

      {:ok, _} =
        Heron.create_run(%{
          migration_name: "cursor_test_record",
          migration_timestamp: "10000000000003"
        })

      :ok
    end

    test "processes all batches using cursor without cycle detection failure" do
      run = create_run(TestMigrations.CursorBased)
      {result, events} = collect_events(TestMigrations.CursorBased, run)

      assert result == :ok
      assert Enum.any?(events, &match?({:started, _}, &1))
      assert Enum.any?(events, &match?({:completed, _}, &1))

      batch_events = Enum.filter(events, &match?({:batch, _}, &1))
      assert length(batch_events) == 3

      run = Heron.get_run(run.id)
      assert run.status == :completed
      assert run.records_processed == 3
      assert run.batches_processed == 3
    end
  end

  describe "run/3 with integer cursor migration" do
    setup do
      Repo.query!("""
      CREATE TABLE datamigration_integer_cursor_records (
        id integer PRIMARY KEY,
        processed boolean NOT NULL DEFAULT false
      )
      """)

      Repo.query!("""
      INSERT INTO datamigration_integer_cursor_records (id, processed)
      VALUES (1, false), (2, false), (3, false)
      """)

      :ok
    end

    test "processes all batches without cursor type errors" do
      run = create_run(TestMigrations.IntegerCursor)
      {result, events} = collect_events(TestMigrations.IntegerCursor, run)

      assert result == :ok

      batch_events = Enum.filter(events, &match?({:batch, _}, &1))
      assert length(batch_events) == 3

      run = Heron.get_run(run.id)
      assert run.status == :completed
      assert run.records_processed == 3
      assert run.batches_processed == 3

      remaining =
        TestMigrations.IntegerCursor.Record
        |> where([r], r.processed == false)
        |> Repo.aggregate(:count)

      assert remaining == 0
    end
  end

  describe "run/3 with verify/1" do
    setup do
      Repo.query!("""
      CREATE TABLE datamigration_verify_records (
        id integer PRIMARY KEY,
        processed boolean NOT NULL DEFAULT false
      )
      """)

      Repo.query!("""
      INSERT INTO datamigration_verify_records (id, processed)
      VALUES (1, false), (2, false), (3, false)
      """)

      :ok
    end

    defp processed_ids do
      TestMigrations.Verifying.Record
      |> where([r], r.processed)
      |> select([r], r.id)
      |> order_by([r], r.id)
      |> Repo.all()
    end

    test "verifies only the first batches_to_verify batches, passing the selected records" do
      run = create_run(TestMigrations.Verifying)
      {result, _events} = collect_events(TestMigrations.Verifying, run)

      assert result == :ok
      assert_received {:verified, [%{id: 1}]}
      assert_received {:verified, [%{id: 2}]}
      refute_received {:verified, _}

      run = Heron.get_run(run.id)
      assert run.status == :completed
      assert run.batches_processed == 3
      assert processed_ids() == [1, 2, 3]
    end

    test "logs which batches were verified" do
      run = create_run(TestMigrations.Verifying)
      {:ok, _} = Heron.mark_run_running(run)
      assert {:done, _run} = drain(TestMigrations.Verifying, run)

      messages = run |> Heron.list_log_entries() |> Enum.map(& &1.message)

      assert "Batch 1 processed (1 records, verified)" in messages
      assert "Batch 2 processed (1 records, verified)" in messages
      assert "Batch 3 processed (1 records)" in messages
    end

    test "continues the count when resuming a run that already processed batches" do
      run = create_run(TestMigrations.Verifying)
      {:ok, run} = Heron.update_run(run, %{batches_processed: 1})

      collect_events(TestMigrations.Verifying, run)

      assert_received {:verified, [%{id: 1}]}
      refute_received {:verified, _}
    end

    test "does not verify reverse runs" do
      Repo.update_all(TestMigrations.Verifying.Record, set: [processed: true])
      run = create_run(TestMigrations.Verifying, direction: :reverse)

      assert {:ok, _events} = collect_events(TestMigrations.Verifying, run)
      refute_received {:verified, _}
      assert processed_ids() == []
    end

    test "fails the run and rolls back a transactional batch when verify/1 returns an error" do
      run = create_run(TestMigrations.VerifyFailing)
      {result, events} = collect_events(TestMigrations.VerifyFailing, run)

      assert {:error, "verify failed for batch 1: {:verification_mismatch, [%{id: 1}]}"} = result
      assert Enum.any?(events, &match?({:failed, _, "verify failed for batch 1" <> _}, &1))

      run = Heron.get_run(run.id)
      assert run.status == :failed
      assert run.batches_processed == 0
      assert run.error == %{"kind" => "verification_mismatch", "hook" => "verify", "at_record" => 0}
      assert processed_ids() == []
    end

    test "fails the run when verify/1 raises, leaving a non-transactional batch applied" do
      run = create_run(TestMigrations.VerifyRaising)
      {result, _events} = collect_events(TestMigrations.VerifyRaising, run)

      assert {:error, "verify failed for batch 1: raised RuntimeError: verification crashed"} = result

      run = Heron.get_run(run.id)
      assert run.status == :failed
      assert %{"kind" => "RuntimeError", "hook" => "verify"} = run.error
      assert processed_ids() == [1]
    end

    test "fails the run and rolls back a transactional batch when verify/1 throws" do
      run = create_run(TestMigrations.VerifyThrowing)
      {result, _events} = collect_events(TestMigrations.VerifyThrowing, run)

      assert {:error, "verify failed for batch 1: {:throw, :verification_thrown}"} = result

      run = Heron.get_run(run.id)
      assert run.status == :failed
      assert run.batches_processed == 0
      assert run.error == %{"kind" => "throw", "hook" => "verify", "at_record" => 0}
      assert processed_ids() == []
    end

    test "fails the run when verify/1 exits, leaving a non-transactional batch applied" do
      run = create_run(TestMigrations.VerifyExiting)
      {result, _events} = collect_events(TestMigrations.VerifyExiting, run)

      assert {:error, "verify failed for batch 1: {:exit, :verification_exited}"} = result

      run = Heron.get_run(run.id)
      assert run.status == :failed
      assert run.error == %{"kind" => "exit", "hook" => "verify", "at_record" => 0}
      assert processed_ids() == [1]
    end
  end

  describe "run/3 with after_run cleanup" do
    setup do
      Repo.query!("""
      CREATE TABLE datamigration_after_run_cleanup_records (
        id integer PRIMARY KEY,
        processed boolean NOT NULL DEFAULT false
      )
      """)

      Repo.query!("""
      INSERT INTO datamigration_after_run_cleanup_records (id, processed)
      VALUES (1, false)
      """)

      :ok
    end

    test "drops the temp table after completion" do
      run = create_run(TestMigrations.AfterRunCleanup)
      {result, _events} = collect_events(TestMigrations.AfterRunCleanup, run)

      assert result == :ok

      %{rows: [[exists]]} =
        Repo.query!("""
        SELECT EXISTS (
          SELECT 1
          FROM information_schema.tables
          WHERE table_name = 'datamigration_after_run_cleanup_records'
        )
        """)

      assert exists == false
    end
  end

  describe "run/3 with after_run failure" do
    test "persists returned errors as failed runs" do
      run = create_run(TestMigrations.AfterRunFailing)
      {result, events} = collect_events(TestMigrations.AfterRunFailing, run)

      assert {:error, "after_run failed: \"cleanup blew up\""} = result

      assert Enum.any?(events, fn
               {:failed, %{status: :failed, error_message: "after_run failed: \"cleanup blew up\""},
                "after_run failed: \"cleanup blew up\""} ->
                 true

               _ ->
                 false
             end)

      run = Heron.get_run(run.id)
      assert run.status == :failed
      assert run.error_message == "after_run failed: \"cleanup blew up\""
    end

    test "persists raised errors as failed runs" do
      run = create_run(TestMigrations.AfterRunRaising)
      {result, events} = collect_events(TestMigrations.AfterRunRaising, run)

      assert {:error, "after_run failed: \"raised Elixir.RuntimeError: after run crashed\""} = result

      assert Enum.any?(events, fn
               {:failed,
                %{
                  status: :failed,
                  error_message: "after_run failed: \"raised Elixir.RuntimeError: after run crashed\""
                }, "after_run failed: \"raised Elixir.RuntimeError: after run crashed\""} ->
                 true

               _ ->
                 false
             end)

      run = Heron.get_run(run.id)
      assert run.status == :failed
      assert run.error_message == "after_run failed: \"raised Elixir.RuntimeError: after run crashed\""
    end
  end

  describe "run/3 with resumed cursor state" do
    setup do
      Repo.query!("""
      CREATE TABLE datamigration_cursor_resume_cleanup_records (
        id integer PRIMARY KEY
      )
      """)

      Repo.query!("""
      INSERT INTO datamigration_cursor_resume_cleanup_records (id)
      VALUES (1), (2), (3)
      """)

      :ok
    end

    test "continues from the copied cursor and cleans up when complete" do
      {:ok, run} =
        Heron.create_run(%{
          migration_name: "CursorResumeCleanup",
          migration_timestamp: TestMigrations.CursorResumeCleanup.__migration_timestamp__(),
          status: :pending,
          cursor: "1",
          batches_processed: 1,
          records_processed: 1
        })

      {result, events} = collect_events(TestMigrations.CursorResumeCleanup, run)

      assert result == :ok

      batch_events = Enum.filter(events, &match?({:batch, _}, &1))
      assert length(batch_events) == 2

      run = Heron.get_run(run.id)
      assert run.status == :completed
      assert run.cursor == "3"
      assert run.records_processed == 3
      assert run.batches_processed == 3

      %{rows: [[exists]]} =
        Repo.query!("""
        SELECT EXISTS (
          SELECT 1
          FROM information_schema.tables
          WHERE table_name = 'datamigration_cursor_resume_cleanup_records'
        )
        """)

      assert exists == false
    end
  end

  describe "run/3 with metadata-scoped query" do
    setup do
      {:ok, _} =
        Heron.create_run(%{
          migration_name: "targeted_record",
          migration_timestamp: "10000000000021"
        })

      {:ok, _} =
        Heron.create_run(%{
          migration_name: "other_record",
          migration_timestamp: "10000000000022"
        })

      :ok
    end

    test "passes the run into query execution" do
      {:ok, run} =
        Heron.create_run(%{
          migration_name: "MetadataScoped",
          migration_timestamp: TestMigrations.MetadataScoped.__migration_timestamp__(),
          metadata: %{"target_name" => "targeted_record"}
        })

      {result, events} = collect_events(TestMigrations.MetadataScoped, run)

      assert result == :ok

      batch_events = Enum.filter(events, &match?({:batch, _}, &1))
      assert length(batch_events) == 1

      run = Heron.get_run(run.id)
      assert run.status == :completed
      assert run.records_processed == 1
      assert run.batches_processed == 1
    end
  end

  describe "run/3 with backfill strategy" do
    setup do
      {:ok, _} =
        Heron.create_run(%{
          migration_name: "Backfill Example",
          migration_timestamp: "20260101000001"
        })

      {:ok, _} =
        Heron.create_run(%{
          migration_name: "Backfill Example",
          migration_timestamp: "20260101000002"
        })

      :ok
    end

    test "processes all batches to completion without storing cursor" do
      run = create_run(TestMigrations.Backfill)
      {result, events} = collect_events(TestMigrations.Backfill, run)

      assert result == :ok
      assert Enum.any?(events, &match?({:started, _}, &1))
      assert Enum.any?(events, &match?({:completed, _}, &1))

      batch_events = Enum.filter(events, &match?({:batch, _}, &1))
      assert length(batch_events) == 2

      run = Heron.get_run(run.id)
      assert run.status == :completed
      assert run.records_processed == 2
      assert run.batches_processed == 2
      assert is_nil(run.cursor)
    end
  end

  describe "runaway protection" do
    setup do
      {:ok, _} =
        Heron.create_run(%{
          migration_name: "Runaway Example",
          migration_timestamp: "20260201000001"
        })

      :ok
    end

    defp runaway_run(module, attrs) do
      name = module |> Module.split() |> List.last()

      {:ok, run} =
        Heron.create_run(
          Map.merge(
            %{migration_name: name, migration_timestamp: module.__migration_timestamp__()},
            attrs
          )
        )

      {:ok, run} = Runner.mark_running(run)
      run
    end

    test "fails a run that processes more records than the factor allows" do
      run = runaway_run(TestMigrations.RunawayBackfill, %{total_count: 1})

      {result, events} = collect_events(TestMigrations.RunawayBackfill, run)

      assert {:error, message} = result
      assert message =~ "not consuming its records"
      assert Enum.any?(events, &match?({:failed, _, _}, &1))

      run = Heron.get_run(run.id)
      assert run.status == :failed
      assert run.error_message =~ "not consuming its records"
    end

    test "reports the counts that tripped the check" do
      run = runaway_run(TestMigrations.RunawayBackfill, %{total_count: 1})

      {:error, _run, message} = drain(TestMigrations.RunawayBackfill, run)

      assert message =~ "processing 3 records"
      assert message =~ "more than 2x the 1 records"
      assert message =~ "migrate_batch/2 is not consuming"
      assert message =~ "match query/1"
    end

    test "names the reverse callbacks when the run is reverting" do
      run = runaway_run(TestMigrations.RunawayBackfill, %{total_count: 1, direction: :reverse})

      {:error, _run, message} = drain(TestMigrations.RunawayBackfill, run)

      assert message =~ "reverse_batch/2 is not consuming"
      assert message =~ "match reverse_query/1"
      refute message =~ "migrate_batch/2"
      refute message =~ ~r/(?<!reverse_)query\/1/
    end

    test "does not fire while the run is under the factor" do
      run = runaway_run(TestMigrations.RunawayBackfill, %{total_count: 1})

      assert {:continue, run, _} = Runner.execute_batch(TestMigrations.RunawayBackfill, run)
      assert {:continue, run, _} = Runner.execute_batch(TestMigrations.RunawayBackfill, run)

      assert run.status == :running
    end

    test "does not fire when max_records_factor is nil" do
      run = runaway_run(TestMigrations.RunawayUnbounded, %{total_count: 1})

      Enum.reduce(1..5, run, fn _, run ->
        assert {:continue, run, _} = Runner.execute_batch(TestMigrations.RunawayUnbounded, run)
        run
      end)
    end

    test "does not fire when total_count is nil" do
      run = runaway_run(TestMigrations.RunawayBackfill, %{total_count: nil})

      Enum.reduce(1..5, run, fn _, run ->
        assert {:continue, run, _} = Runner.execute_batch(TestMigrations.RunawayBackfill, run)
        run
      end)
    end

    test "counts again once records appear in a run that matched none when it started" do
      run = runaway_run(TestMigrations.RunawayBackfill, %{total_count: 0})

      assert {:continue, run, _} = Runner.execute_batch(TestMigrations.RunawayBackfill, run)

      assert run.total_count == 2
      assert Heron.get_run(run.id).total_count == 2
    end

    test "fails a run that matched no records when it started and doesn't consume the ones that appear" do
      run = runaway_run(TestMigrations.RunawayBackfill, %{total_count: 0})

      {:error, _run, message} = drain(TestMigrations.RunawayBackfill, run)

      assert message =~ "more than 2x the 2 records"
    end

    test "measures records processed by this run, not counters carried over from a resume" do
      run =
        runaway_run(TestMigrations.RunawayBackfill, %{
          total_count: 1,
          records_processed: 500,
          records_baseline: 500
        })

      assert {:continue, run, _} = Runner.execute_batch(TestMigrations.RunawayBackfill, run)
      assert run.records_processed == 501
      assert run.status == :running
    end
  end

  describe "execute_batch/3" do
    setup do
      {:ok, record} =
        Heron.create_run(%{
          migration_name: "batch_test_record",
          migration_timestamp: "10000000000001"
        })

      %{test_record: record}
    end

    test "returns {:done, run} for empty query" do
      run = create_run(TestMigrations.Noop)
      {:ok, run} = Runner.mark_running(run)

      assert {:done, run} = Runner.execute_batch(TestMigrations.Noop, run)
      assert run.status == :completed
    end

    test "returns {:continue, run, batch_ids} when records remain", %{test_record: _} do
      run = create_run(TestMigrations.Batch)
      {:ok, run} = Runner.mark_running(run)

      assert {:continue, run, batch_ids} = Runner.execute_batch(TestMigrations.Batch, run)
      assert run.batches_processed == 1
      assert run.records_processed == 1
      assert length(batch_ids) == 1
    end

    test "turns a DBConnection.ConnectionError from query/1 into a friendly error_message" do
      run = create_run(Heron.Test.Migrations.RaiseInQuery)
      {:ok, run} = Runner.mark_running(run)

      {result, log} =
        ExUnit.CaptureLog.with_log(fn ->
          Runner.execute_batch(Heron.Test.Migrations.RaiseInQuery, run, fn _, _, _ -> :ok end)
        end)

      assert {:error, failed_run, message} = result
      assert log =~ "Heron.Test.Migrations.RaiseInQuery batch failed: db_connection[timeout]"
      assert log =~ "raise_in_query.ex"
      refute log =~ "tcp recv"

      assert message =~ "Database query timed out"
      assert failed_run.status == :failed
      assert failed_run.error_message =~ "Database query timed out"
    end

    test "turns a Postgrex.Error :query_canceled from query/1 into a friendly error_message" do
      run = create_run(Heron.Test.Migrations.RaiseQueryCanceled)
      {:ok, run} = Runner.mark_running(run)

      assert {:error, failed_run, message} =
               Runner.execute_batch(
                 Heron.Test.Migrations.RaiseQueryCanceled,
                 run,
                 fn _, _, _ -> :ok end
               )

      assert message =~ "Database query timed out"
      assert failed_run.status == :failed
      assert failed_run.error_message =~ "Database query timed out"
    end
  end

  describe "execute_batch/3 with cursor query that specifies order_by" do
    test "raises ArgumentError" do
      run = create_run(TestMigrations.CursorWithOrderBy)
      {:ok, run} = Runner.mark_running(run)

      assert_raise ArgumentError, ~r/must not include its own order_by/, fn ->
        Runner.execute_batch(TestMigrations.CursorWithOrderBy, run, fn _, _, _ -> :ok end)
      end
    end
  end

  describe "resolve_module/1" do
    test "resolves the module from the run's timestamp" do
      run = create_run(TestMigrations.Noop)
      assert {:ok, TestMigrations.Noop} = Runner.resolve_module(run)
    end

    test "returns error for an unknown timestamp" do
      run = create(Heron.Run, migration_timestamp: "29991231235959")
      assert {:error, _} = Runner.resolve_module(run)
    end
  end

  describe "mark_running/2" do
    test "reports the terminal row when it was stopped concurrently" do
      run = create_run(TestMigrations.Noop)
      {:ok, _stopped} = Heron.stop_run(run)

      assert {:terminal, terminal} = Runner.mark_running(run)
      assert terminal.status == :stopped

      assert Heron.get_run(run.id).status == :stopped
    end

    test "reports the terminal row for a failed run" do
      run = create_run(TestMigrations.Noop)
      {:ok, running} = Runner.mark_running(run)
      {:ok, _} = Runner.fail_run(running, "boom", Runner.default_on_log(), %{kind: "test"})

      assert {:terminal, terminal} = Runner.mark_running(Heron.get_run(run.id))
      assert terminal.status == :failed
    end

    test "keeps a running run runnable so an orphaned run can resume" do
      run = create_run(TestMigrations.Noop)
      {:ok, running} = Runner.mark_running(run)

      assert {:ok, resumed} = Runner.mark_running(running)
      assert resumed.status == :running
    end

    test "does not trust a stale :running struct whose row was stopped" do
      run = create_run(TestMigrations.Noop)
      {:ok, running} = Runner.mark_running(run)
      {:ok, _} = Heron.stop_run(running)

      assert {:terminal, terminal} = Runner.mark_running(running)
      assert terminal.status == :stopped
    end
  end

  describe "maybe_before_run/3 when the hook stops its own run" do
    test "reports :stopped and does not stamp before_run_completed_at" do
      run = create_run(TestMigrations.StopDuringBeforeRun)
      {:ok, run} = Runner.mark_running(run)

      assert {:terminal, terminal} = Runner.maybe_before_run(TestMigrations.StopDuringBeforeRun, run)
      assert terminal.status == :stopped

      stopped = Heron.get_run(run.id)
      assert stopped.before_run_completed_at == nil
    end

    test "reports :stopped when the stop committed before the hook ran" do
      run = create_run(TestMigrations.StopDuringBeforeRun)
      {:ok, run} = Runner.mark_running(run)
      {:ok, _} = Heron.stop_run(run)

      assert {:terminal, terminal} = Runner.maybe_before_run(TestMigrations.StopDuringBeforeRun, run)
      assert terminal.status == :stopped
    end
  end

  describe "execute_batch/3 when the run reached a non-stopped terminal state" do
    test "reports the actual status instead of completing a failed run" do
      run = create_run(TestMigrations.Noop)
      {:ok, run} = Runner.mark_running(run)

      {:ok, failed} = Runner.fail_run(run, "boom", Runner.default_on_log(), %{kind: "test"})
      assert failed.status == :failed

      assert {:terminal, terminal} = Runner.execute_batch(TestMigrations.Noop, run)
      assert terminal.status == :failed
    end
  end

  describe "run/3 terminal events" do
    test "emits :stopped and returns an error for a run stopped mid-flight" do
      run = create_run(TestMigrations.StopDuringBeforeRun)
      {result, events} = collect_events(TestMigrations.StopDuringBeforeRun, run)

      assert {:error, "Migration was stopped"} = result
      assert Enum.any?(events, &match?({:stopped, _}, &1))
      refute Enum.any?(events, &match?({:failed, _, _}, &1))
    end

    test "returns an error when before_run/1 fails and the run was already stopped" do
      run = create_run(TestMigrations.BeforeRunFailingStopped)
      {result, events} = collect_events(TestMigrations.BeforeRunFailingStopped, run)

      assert {:error, "Migration was stopped"} = result
      assert Enum.any?(events, &match?({:stopped, _}, &1))
      assert Heron.get_run(run.id).status == :stopped
    end

    test "returns an error for a run failed by another writer" do
      run = create_run(TestMigrations.Noop)
      {:ok, running} = Runner.mark_running(run)
      {:ok, _} = Runner.fail_run(running, "boom", Runner.default_on_log(), %{kind: "test"})

      {result, events} = collect_events(TestMigrations.Noop, running)

      assert {:error, "boom"} = result
      assert Enum.any?(events, &match?({:failed, _, _}, &1))
    end

    test "returns :ok for a run completed by another writer" do
      run = create_run(TestMigrations.Noop)
      {:ok, running} = Runner.mark_running(run)

      {:ok, _} =
        Heron.update_active_run(running, %{status: :completed, completed_at: DateTime.utc_now()})

      {result, events} = collect_events(TestMigrations.Noop, running)

      assert result == :ok
      assert Enum.any?(events, &match?({:completed, _}, &1))
    end

    test "emits :completed for a run completed concurrently" do
      run = create_run(TestMigrations.Noop)
      {:ok, running} = Runner.mark_running(run)

      {:ok, _} =
        Heron.update_active_run(running, %{status: :completed, completed_at: DateTime.utc_now()})

      assert {:terminal, terminal} = Runner.execute_batch(TestMigrations.Noop, running)
      assert terminal.status == :completed
    end

    test "does not start or run before_run/1 for an already failed run" do
      run = create_run(TestMigrations.RecordsBeforeRun)
      {:ok, running} = Runner.mark_running(run)
      {:ok, _} = Runner.fail_run(running, "boom", Runner.default_on_log(), %{kind: "test"})
      :persistent_term.erase({TestMigrations.RecordsBeforeRun, run.id})

      {result, events} = collect_events(TestMigrations.RecordsBeforeRun, Heron.get_run(run.id))

      assert {:error, "boom"} = result
      refute Enum.any?(events, &match?({:started, _}, &1))
      assert catch_error(:persistent_term.get({TestMigrations.RecordsBeforeRun, run.id}))
    end

    test "does not start or run before_run/1 for an already stopped run" do
      run = create_run(TestMigrations.RecordsBeforeRun)
      {:ok, _} = Heron.stop_run(run)
      :persistent_term.erase({TestMigrations.RecordsBeforeRun, run.id})

      {result, events} = collect_events(TestMigrations.RecordsBeforeRun, Heron.get_run(run.id))

      assert {:error, "Migration was stopped"} = result
      refute Enum.any?(events, &match?({:started, _}, &1))
      assert catch_error(:persistent_term.get({TestMigrations.RecordsBeforeRun, run.id}))
    end

    test "reports a concurrently failed run as failed, not stopped" do
      run = create_run(TestMigrations.Noop)
      {:ok, running} = Runner.mark_running(run)
      {:ok, _failed} = Runner.fail_run(running, "boom", Runner.default_on_log(), %{kind: "test"})

      assert {:terminal, terminal} = Runner.execute_batch(TestMigrations.Noop, running)
      assert terminal.status == :failed
    end
  end

  describe "complete/3 when a stop commits before after_run/1" do
    test "does not run the hook and reports the terminal run" do
      run = create_run(TestMigrations.StopDuringAfterRun)
      {:ok, run} = Runner.mark_running(run)
      {:ok, _} = Heron.stop_run(run)

      :persistent_term.erase({TestMigrations.StopDuringAfterRun, run.id})

      assert {:terminal, terminal} = Runner.execute_batch(TestMigrations.StopDuringAfterRun, run)
      assert terminal.status == :stopped

      assert catch_error(:persistent_term.get({TestMigrations.StopDuringAfterRun, run.id}))
    end

    test "runs the hook and completes while the run is active" do
      run = create_run(TestMigrations.StopDuringAfterRun)
      {:ok, run} = Runner.mark_running(run)

      assert {:done, done} = Runner.execute_batch(TestMigrations.StopDuringAfterRun, run)
      assert done.status == :completed
      assert :persistent_term.get({TestMigrations.StopDuringAfterRun, run.id}) == :after_run_ran
    end
  end

  describe "check_skip/3 when a stop commits first" do
    test "leaves the stopped run stopped" do
      run = create_run(TestMigrations.Skippable)
      {:ok, _} = Heron.stop_run(run)

      assert {:terminal, stopped} = Runner.check_skip(TestMigrations.Skippable, run)

      assert stopped.status == :stopped
      assert Heron.get_run(run.id).status == :stopped
    end

    test "does not call skip?/0" do
      run = create_run(TestMigrations.RecordsSkip)
      {:ok, _} = Heron.stop_run(run)
      :persistent_term.erase({TestMigrations.RecordsSkip, self()})

      assert {:terminal, _stopped} = Runner.check_skip(TestMigrations.RecordsSkip, run)

      assert catch_error(:persistent_term.get({TestMigrations.RecordsSkip, self()}))
    end
  end

  describe "fail_run/4" do
    test "returns {:ok, run} and marks the run failed when it was still running" do
      run = create_run(TestMigrations.Noop)
      {:ok, running} = Runner.mark_running(run)

      assert {:ok, failed} = Runner.fail_run(running, "boom", Runner.default_on_log(), %{kind: "test"})

      assert failed.status == :failed
      assert failed.error_message == "boom"
    end

    test "returns {:terminal, run} and leaves a stopped run alone" do
      run = create_run(TestMigrations.Noop)
      {:ok, _stopped} = Heron.stop_run(run)

      assert {:terminal, untouched} = Runner.fail_run(run, "boom", Runner.default_on_log(), %{kind: "test"})

      assert untouched.status == :stopped
      assert untouched.error_message == nil
    end
  end

  describe "execute_batch/3 when the run is stopped mid-batch" do
    test "returns {:terminal, run} and refuses the progress write when the batch succeeds" do
      run = create_run(TestMigrations.StopDuringBatch)
      {:ok, run} = Runner.mark_running(run)

      assert {:terminal, stopped} = Runner.execute_batch(TestMigrations.StopDuringBatch, run)

      assert stopped.status == :stopped
      assert stopped.batches_processed == 0
      assert stopped.error_message == nil
    end

    test "returns {:terminal, run} when the batch returns an error after the stop" do
      run = create_run(TestMigrations.StopDuringBatchErrorReturn)
      {:ok, run} = Runner.mark_running(run)

      assert {:terminal, stopped} = Runner.execute_batch(TestMigrations.StopDuringBatchErrorReturn, run)

      assert stopped.status == :stopped
      assert stopped.error_message == nil
    end

    test "still fails the run for a genuine batch error while it is running" do
      {:ok, _target} =
        Heron.create_run(%{
          migration_name: "failing_test_record",
          migration_timestamp: "19700101000099"
        })

      run = create_run(TestMigrations.Failing)
      {:ok, run} = Runner.mark_running(run)

      assert {:error, failed, message} = Runner.execute_batch(TestMigrations.Failing, run)

      assert failed.status == :failed
      assert message =~ "Batch failed"
    end
  end

  describe "execute_batch/3 with a transactional batch that exceeds query_timeout_ms" do
    setup do
      {:ok, _target} =
        Heron.create_run(%{
          migration_name: "statement_timeout_test_record",
          migration_timestamp: "19700101000098"
        })

      :ok
    end

    test "fails the run with a timeout from the server-side statement_timeout" do
      run = create_run(TestMigrations.StatementTimeout)
      {:ok, run} = Runner.mark_running(run)

      assert {:error, failed, message} = Runner.execute_batch(TestMigrations.StatementTimeout, run)

      assert failed.status == :failed
      assert message =~ "timed out"
    end

    test "rolls back the batch's writes" do
      run = create_run(TestMigrations.StatementTimeout)
      {:ok, run} = Runner.mark_running(run)

      {:error, _failed, message} = Runner.execute_batch(TestMigrations.StatementTimeout, run)

      messages = run |> Heron.list_log_entries() |> Enum.map(& &1.message)
      refute "inside batch" in messages
      assert message in messages
    end
  end
end

defmodule Heron.RunnerReversibleTableTest do
  # Not async: creates/drops datamigration_reversible_records, a fixed table
  # name also used by HeronTest. Shared DDL can't run concurrently.
  use Heron.DataCase, async: false

  import Ecto.Query

  alias Heron.Runner
  alias Heron.Test.Fixtures, as: TestMigrations
  alias Heron.TestRepo, as: Repo

  setup do
    Repo.query!("DROP TABLE IF EXISTS datamigration_reversible_records")

    Repo.query!("""
    CREATE TABLE datamigration_reversible_records (
      id integer PRIMARY KEY,
      processed boolean NOT NULL DEFAULT false
    )
    """)

    Repo.query!("""
    INSERT INTO datamigration_reversible_records (id, processed)
    VALUES (1, true), (2, true), (3, true)
    """)

    :ok
  end

  defp create_run(module, direction) do
    name = module |> Module.split() |> List.last()
    timestamp = module.__migration_timestamp__()

    {:ok, run} =
      Heron.create_run(%{
        migration_name: name,
        migration_timestamp: timestamp,
        direction: direction
      })

    run
  end

  test "dispatches to reverse_query/1 and reverse_batch/2" do
    run = create_run(TestMigrations.Reversible, :reverse)
    assert :ok = Runner.run(TestMigrations.Reversible, run)

    reverted =
      TestMigrations.Reversible.Record
      |> where([r], r.processed == false)
      |> Repo.aggregate(:count)

    assert reverted == 3
  end

  test "a forward run then a reverse run round-trips the state" do
    Repo.update_all(TestMigrations.Reversible.Record, set: [processed: false])

    forward = create_run(TestMigrations.Reversible, :forward)
    assert :ok = Runner.run(TestMigrations.Reversible, forward)

    assert Repo.aggregate(where(TestMigrations.Reversible.Record, [r], r.processed == true), :count) == 3

    reverse = create_run(TestMigrations.Reversible, :reverse)
    assert :ok = Runner.run(TestMigrations.Reversible, reverse)

    assert Repo.aggregate(where(TestMigrations.Reversible.Record, [r], r.processed == false), :count) == 3
  end
end
