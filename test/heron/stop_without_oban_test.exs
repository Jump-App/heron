defmodule Heron.StopWithoutObanTest do
  # Points Heron at an Oban instance that isn't running, for the whole VM.
  use Heron.DataCase, async: false

  alias Heron.Test.Fixtures.Noop

  test "stops a run when no Oban instance is running" do
    put_heron_env(:oban, Heron.StopWithoutObanTest.NotStarted)
    {:ok, run} = Heron.begin_migration(Noop)

    assert {:ok, %Heron.Run{status: :stopped}} = Heron.stop_run(run)
    assert Enum.any?(Heron.list_log_entries(run), &(&1.message == "Migration stopped"))
  end
end
