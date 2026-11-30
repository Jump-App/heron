defmodule Heron.ResumeTest do
  use Heron.DataCase, async: true

  alias Heron.Test.Fixtures.CountsBothWays
  alias Heron.Test.Fixtures.Noop

  defp stopped_run(metadata) do
    {:ok, run} = Heron.begin_migration(Noop, metadata: metadata)
    {:ok, stopped} = Heron.stop_run(run)
    stopped
  end

  test "keeps the run's metadata" do
    run = stopped_run(%{"account_id" => "acct_1"})

    assert {:ok, resumed} = Heron.resume(run)

    assert resumed.metadata == %{"account_id" => "acct_1"}
  end

  test "continues the stopped run's progress" do
    run = stopped_run(%{"account_id" => "acct_1"})
    progress(run)

    assert {:ok, resumed} = Heron.resume(Heron.get_run(run.id))

    assert %Heron.Run{cursor: "42", records_processed: 7, batches_processed: 3} = Heron.get_run(resumed.id)
  end

  test "a start with different metadata begins from scratch instead of continuing another scope" do
    run = stopped_run(%{"account_id" => "acct_1"})
    progress(run)

    assert {:ok, started} = Heron.start(Noop, metadata: %{"account_id" => "acct_2"})

    assert %Heron.Run{cursor: nil, records_processed: 0, batches_processed: 0, before_run_completed_at: nil} =
             Heron.get_run(started.id)
  end

  test "a revert runs with the forward run's metadata" do
    create(Heron.Run,
      migration_name: "CountsBothWays",
      migration_timestamp: CountsBothWays.__migration_timestamp__(),
      status: :completed,
      metadata: %{"account_id" => "acct_1"}
    )

    assert {:ok, revert} = Heron.revert(CountsBothWays)

    assert revert.direction == :reverse
    assert revert.metadata == %{"account_id" => "acct_1"}
  end

  defp progress(run) do
    Repo.update_all(from(r in Heron.Run, where: r.id == ^run.id),
      set: [cursor: "42", records_processed: 7, batches_processed: 3, before_run_completed_at: DateTime.utc_now()]
    )
  end

  test "refuses a run that a newer run has superseded" do
    older = stopped_run(%{"account_id" => "acct_1"})
    {:ok, newer} = Heron.resume(older)
    {:ok, _stopped} = Heron.stop_run(newer)

    assert {:error, :superseded} = Heron.resume(older)
  end

  test "continues in the run's direction" do
    run = stopped_run(%{})

    assert {:ok, %Heron.Run{direction: :forward, status: :pending}} = Heron.resume(run)
  end

  test "refuses a run that is neither failed nor stopped" do
    {:ok, run} = Heron.begin_migration(Noop)

    assert Heron.resume(run) == {:error, :not_resumable}
  end

  test "a start with the same metadata in another form continues the stopped run" do
    {:ok, run} = Heron.begin_migration(Noop, metadata: %{scope: "x"})
    {:ok, stopped} = Heron.stop_run(run)
    progress(stopped)

    assert {:ok, started} = Heron.begin_migration(Noop, metadata: %{scope: "x"})

    assert started.metadata == %{"scope" => "x"}
    assert %Heron.Run{cursor: "42", records_processed: 7} = Heron.get_run(started.id)
  end

  test "metadata that can't be stored as JSON is refused" do
    assert {:error, {:invalid_metadata, _message}} = Heron.begin_migration(Noop, metadata: %{pid: self()})

    assert Heron.latest_run_for_timestamp(Noop.__migration_timestamp__()) == nil
  end

  test "stores where a run was started from" do
    {:ok, run} = Heron.begin_migration(Noop, origin: %{started_by: "alice"})

    assert run.origin == %{"started_by" => "alice"}
  end

  test "a resume with a different origin continues the stopped run" do
    {:ok, run} = Heron.begin_migration(Noop, metadata: %{"account_id" => "acct_1"}, origin: %{"by" => "auto"})
    {:ok, stopped} = Heron.stop_run(run)
    progress(stopped)

    assert {:ok, resumed} = Heron.resume(Heron.get_run(run.id), origin: %{"by" => "alice"})

    assert %Heron.Run{cursor: "42", records_processed: 7, origin: %{"by" => "alice"}} = Heron.get_run(resumed.id)
  end

  test "doesn't carry a run's origin over to the next run" do
    {:ok, run} = Heron.begin_migration(Noop, origin: %{"by" => "alice"})
    {:ok, stopped} = Heron.stop_run(run)

    assert {:ok, resumed} = Heron.resume(stopped)

    assert resumed.origin == %{}
  end

  test "an origin that can't be stored as JSON is refused" do
    assert {:error, {:invalid_origin, _message}} = Heron.begin_migration(Noop, origin: %{pid: self()})
  end
end
