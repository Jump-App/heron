defmodule Heron.Test.Fixtures.DepInvalidList do
  @moduledoc false

  use Heron.Migration,
    description: "Returns an invalid dependencies/0 value",
    throttle_ms: 1

  alias Heron.Migration

  @impl Migration
  def dependencies, do: "not_a_list"

  @impl Migration
  def query(_run) do
    from(u in "heron_runs", where: false, select: %{id: u.id})
  end

  @impl Migration
  def migrate_batch(_records, _run), do: :ok
end
