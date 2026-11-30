defmodule Heron.ReverseCountTest do
  use Heron.DataCase, async: true

  alias Heron.Test.Fixtures.CountsBothWays
  alias Heron.Test.Fixtures.CountsForwardOnly

  defp revert(module) do
    create(Heron.Run,
      migration_name: Heron.Util.short_name(module),
      migration_timestamp: module.__migration_timestamp__(),
      status: :completed
    )

    {:ok, run} = Heron.start_migration(module, direction: :reverse)
    run
  end

  test "a cursor revert is counted with reverse_total_count/0" do
    assert %Heron.Run{direction: :reverse, total_count: 2} = revert(CountsBothWays)
  end

  test "a cursor revert without reverse_total_count/0 has no count" do
    assert %Heron.Run{direction: :reverse, total_count: nil} = revert(CountsForwardOnly)
  end
end
