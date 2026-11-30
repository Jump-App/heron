defmodule Heron.CursorTest do
  use Heron.DataCase, async: true

  alias Heron.Test.Fixtures.TextIds
  alias Heron.Test.Fixtures.UuidIds

  test "pages through numeric-looking text ids as text" do
    Repo.query!("CREATE TABLE heron_text_id_records (id text PRIMARY KEY, processed boolean NOT NULL DEFAULT false)")
    Repo.query!("INSERT INTO heron_text_id_records (id) VALUES ('001'), ('002'), ('010')")

    assert :ok = Heron.run_now(TextIds)

    assert %Heron.Run{status: :completed, records_processed: 3} =
             Heron.latest_run_for_timestamp(TextIds.__migration_timestamp__())

    assert %{rows: [[0]]} = Repo.query!("SELECT count(*)::int FROM heron_text_id_records WHERE NOT processed")
  end

  describe "uuid ids from a schemaless query" do
    setup do
      Repo.query!("CREATE TABLE heron_uuid_records (id uuid PRIMARY KEY, visits integer NOT NULL DEFAULT 0)")
      Repo.query!("INSERT INTO heron_uuid_records (id) SELECT gen_random_uuid() FROM generate_series(1, 3)")
      :ok
    end

    test "pages through every record once" do
      assert :ok = Heron.run_now(UuidIds)

      assert %Heron.Run{status: :completed, records_processed: 3} =
               Heron.latest_run_for_timestamp(UuidIds.__migration_timestamp__())

      assert %{rows: [[1, 1]]} = Repo.query!("SELECT min(visits), max(visits) FROM heron_uuid_records")
    end

    test "resumes after the stored cursor" do
      {:ok, run} = Heron.begin_migration(UuidIds)
      {:ok, run} = Heron.finalize_run(run, UuidIds, enqueue: false)
      {:ok, run} = Heron.Runner.mark_running(run)
      {:continue, run, _ids} = Heron.Runner.execute_batch(UuidIds, run)
      {:ok, _stopped} = Heron.stop_run(run)

      assert :ok = Heron.run_now(UuidIds)

      assert %{rows: [[1, 1]]} = Repo.query!("SELECT min(visits), max(visits) FROM heron_uuid_records")
    end
  end

  describe "Heron.cursor/1" do
    test "is nil before the first batch" do
      assert Heron.cursor(%{cursor: nil}) == nil
    end

    test "gives back the last processed id as query/1 returned it" do
      Repo.query!("CREATE TABLE heron_text_id_records (id text PRIMARY KEY, processed boolean NOT NULL DEFAULT false)")
      Repo.query!("INSERT INTO heron_text_id_records (id) VALUES ('001'), ('002'), ('010')")

      {:ok, run} = Heron.begin_migration(TextIds)
      {:ok, run} = Heron.finalize_run(run, TextIds, enqueue: false)
      {:ok, run} = Heron.Runner.mark_running(run)
      {:continue, run, _ids} = Heron.Runner.execute_batch(TextIds, run)

      assert Heron.cursor(run) == "001"
    end

    test "gives back a uuid's raw bytes" do
      Repo.query!("CREATE TABLE heron_uuid_records (id uuid PRIMARY KEY, visits integer NOT NULL DEFAULT 0)")
      Repo.query!("INSERT INTO heron_uuid_records (id) SELECT gen_random_uuid() FROM generate_series(1, 3)")
      %{rows: [[first]]} = Repo.query!("SELECT id FROM heron_uuid_records ORDER BY id LIMIT 1")

      {:ok, run} = Heron.begin_migration(UuidIds)
      {:ok, run} = Heron.finalize_run(run, UuidIds, enqueue: false)
      {:ok, run} = Heron.Runner.mark_running(run)
      {:continue, run, _ids} = Heron.Runner.execute_batch(UuidIds, run)

      assert Heron.cursor(run) == first
    end
  end

  test "a backfill doesn't need its records to have an id" do
    Repo.query!("""
    CREATE TABLE heron_keyed_records (
      account_id integer, key text, done boolean NOT NULL DEFAULT false, PRIMARY KEY (account_id, key)
    )
    """)

    Repo.query!("INSERT INTO heron_keyed_records (account_id, key) VALUES (1, 'a'), (1, 'b'), (2, 'a')")

    {:ok, run} = Heron.begin_migration(Heron.Test.Fixtures.CompositeKeyBackfill)
    {:ok, run} = Heron.finalize_run(run, Heron.Test.Fixtures.CompositeKeyBackfill, enqueue: false)
    {:ok, run} = Heron.Runner.mark_running(run)

    assert {:continue, run, [%{account_id: _, key: _}, %{account_id: _, key: _}]} =
             Heron.Runner.execute_batch(Heron.Test.Fixtures.CompositeKeyBackfill, run)

    assert {:continue, run, [%{account_id: _, key: _}]} =
             Heron.Runner.execute_batch(Heron.Test.Fixtures.CompositeKeyBackfill, run)

    assert {:done, _run} = Heron.Runner.execute_batch(Heron.Test.Fixtures.CompositeKeyBackfill, run)
    assert %{rows: [[0]]} = Repo.query!("SELECT count(*)::int FROM heron_keyed_records WHERE NOT done")
  end

  test "a cursor migration whose records have no id fails before its batch runs" do
    create(Heron.Run,
      migration_name: "cursor_without_id_record",
      migration_timestamp: "20260303120011",
      status: :completed
    )

    assert {:error, message} = Heron.run_now(Heron.Test.Fixtures.CursorWithoutId)

    assert message =~ "must return records with an :id field"
    refute message =~ "the batch ran"
  end
end
