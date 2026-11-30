defmodule Heron.EventsTest do
  use Heron.DataCase, async: true

  alias Heron.Events
  alias Heron.Run

  describe "subscribe/1" do
    test "delivers a run's events to its subscribers" do
      run = create(Run, status: :running, started_at: DateTime.utc_now())

      Events.subscribe(run.id)
      Events.started(run)

      run_id = run.id
      assert_receive {:migration_started, ^run_id, %{status: :running}}
    end

    test "does not deliver another run's events" do
      run = create(Run, status: :running)
      other = create(Run, status: :running, migration_timestamp: "20260303120001")

      Events.subscribe(run.id)
      Events.started(other)

      refute_receive {:migration_started, _, _}, 50
    end
  end

  describe "subscribe_all/0" do
    test "delivers every run's events" do
      run = create(Run, status: :running, batches_processed: 3, records_processed: 300)

      Events.subscribe_all()
      Events.batch(run)

      run_id = run.id
      assert_receive {:migration_batch, ^run_id, %{batches_processed: 3, records_processed: 300}}
    end
  end

  describe "failed/2" do
    test "carries the error message" do
      run = create(Run, status: :failed)

      Events.subscribe(run.id)
      Events.failed(run, "boom")

      assert_receive {:migration_failed, _, %{status: :failed, error_message: "boom"}}
    end
  end
end

defmodule Heron.EventsNotifierTest do
  # Notifiers are global config.
  use Heron.DataCase, async: false

  alias Heron.Events
  alias Heron.Run

  setup do
    put_heron_env(:notifiers, [Heron.Test.Notifier])
    :ok
  end

  test "calls each configured notifier with the event and run" do
    put_heron_env(:test_notifier, {self(), :ok})
    run = create(Run, status: :completed)

    Events.completed(run)

    run_id = run.id
    assert_receive {:notified, :completed, ^run_id}
  end

  test "passes the error message on the run to :failed notifiers" do
    put_heron_env(:test_notifier, {self(), :ok})
    run = create(Run, status: :failed)

    Events.subscribe(run.id)
    Events.failed(run, "boom")

    assert_receive {:notified, :failed, _}
    assert_receive {:migration_failed, _, %{error_message: "boom"}}
  end

  test "keeps going when a notifier raises" do
    put_heron_env(:test_notifier, {self(), :raise})
    run = create(Run, status: :stopped)

    Events.subscribe(run.id)
    assert :ok = Events.stopped(run)

    assert_receive {:notified, :stopped, _}
    assert_receive {:migration_stopped, _, %{status: :stopped}}
  end

  test "keeps going when a notifier throws" do
    put_heron_env(:test_notifier, {self(), :throw})
    run = create(Run, status: :pending)

    assert :ok = Events.pending(run)
    assert_receive {:notified, :pending, _}
  end

  test "notifies :started once when a run begins, not on every batch" do
    put_heron_env(:test_notifier, {self(), :ok})
    {:ok, run} = Heron.start(Heron.Test.Fixtures.Noop)

    Oban.drain_queue(queue: :heron, with_recursion: true)

    run_id = run.id
    assert_receive {:notified, :started, ^run_id}
    refute_receive {:notified, :started, ^run_id}, 50
  end
end

defmodule Heron.EventsSynchronousRunTest do
  # Notifiers are global config.
  use Heron.DataCase, async: false

  alias Heron.Test.Fixtures.Batch

  setup do
    put_heron_env(:notifiers, [Heron.Test.Notifier])
    put_heron_env(:test_notifier, {self(), :ok})
    :ok
  end

  test "a synchronous run notifies each lifecycle event and stores its log" do
    create(Heron.Run, migration_name: "batch_test_record", migration_timestamp: "19990101000000", status: :completed)

    assert :ok = Heron.run_now(Batch)

    run = Heron.latest_run_for_timestamp(Batch.__migration_timestamp__())
    run_id = run.id

    assert_received {:notified, :started, ^run_id}
    assert_received {:notified, :batch, ^run_id}
    assert_received {:notified, :completed, ^run_id}

    messages = run |> Heron.list_log_entries() |> Enum.map(& &1.message)
    assert "Migration started" in messages
    assert Enum.any?(messages, &String.starts_with?(&1, "Migration completed"))
  end
end

defmodule Heron.EventsBroadcastFailureTest do
  # Points `:pubsub` at a server that isn't running.
  use Heron.DataCase, async: false

  import ExUnit.CaptureLog

  test "a broadcast that fails is logged and doesn't raise" do
    put_heron_env(:pubsub, Heron.MissingPubSub)
    run = create(Heron.Run, status: :completed)

    log = capture_log(fn -> assert :ok = Heron.Events.completed(run) end)

    assert log =~ "could not broadcast migration_completed"
  end
end
