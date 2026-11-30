defmodule Heron.Test.Fixtures.QueryThrows do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose query throws",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: throw(:query_threw)

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
