defmodule Heron.Test.Fixtures.QueryRaises do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose query raises an ordinary exception",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: raise(ArgumentError, "query exploded")

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
