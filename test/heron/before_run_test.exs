defmodule Heron.BeforeRunTest do
  use Heron.DataCase, async: true

  alias Heron.Test.Fixtures.BeforeRunFailing
  alias Heron.Test.Fixtures.MetadataBeforeRun
  alias Heron.Test.Fixtures.ScopedBackfill

  test "the first batch of a run started in this process sees what before_run/1 stored" do
    assert :ok = Heron.run_now(MetadataBeforeRun)

    assert_received {:query_metadata, %{"scope" => "initialized"}}
  end

  test "the first batch of a run started through Oban sees what before_run/1 stored" do
    {:ok, _run} = Heron.start(MetadataBeforeRun)

    Oban.drain_queue(queue: :heron, with_recursion: true)

    assert_received {:query_metadata, %{"scope" => "initialized"}}
  end

  test "a backfill run in this process is counted after before_run/1 stores what its query needs" do
    assert :ok = Heron.run_now(ScopedBackfill)

    assert %Heron.Run{status: :completed, total_count: 0} =
             Heron.latest_run_for_timestamp(ScopedBackfill.__migration_timestamp__())
  end

  test "a backfill run through Oban is counted after before_run/1 stores what its query needs" do
    {:ok, _run} = Heron.start(ScopedBackfill)

    Oban.drain_queue(queue: :heron, with_recursion: true)

    assert %Heron.Run{status: :completed} = Heron.latest_run_for_timestamp(ScopedBackfill.__migration_timestamp__())
  end

  test "a before_run/1 that fails while the run starts fails the run" do
    assert {:error, {:before_run_failed, "setup blew up"}} = Heron.start_migration(BeforeRunFailing)

    assert %Heron.Run{status: :failed, error_message: "before_run failed: \"setup blew up\""} =
             Heron.latest_run_for_timestamp(BeforeRunFailing.__migration_timestamp__())
  end
end
