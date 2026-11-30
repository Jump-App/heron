defmodule Heron.Test.Fixtures.Skippable do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that skips itself",
    throttle_ms: 1

  alias Heron.Migration

  @impl Migration
  def skip?, do: true

  @impl Migration
  def query(_run) do
    from(u in "heron_runs", where: false, select: %{id: u.id})
  end

  @impl Migration
  def migrate_batch(_records, _run), do: :ok
end
