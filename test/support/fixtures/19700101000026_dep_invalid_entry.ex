defmodule Heron.Test.Fixtures.DepInvalidEntry do
  @moduledoc false

  use Heron.Migration,
    description: "Returns a non-module dependency entry",
    throttle_ms: 1

  alias Heron.Migration

  @impl Migration
  def dependencies, do: ["not_a_module"]

  @impl Migration
  def query(_run) do
    from(u in "heron_runs", where: false, select: %{id: u.id})
  end

  @impl Migration
  def migrate_batch(_records, _run), do: :ok
end
