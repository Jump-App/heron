defmodule Heron.Test.Fixtures.OffPeakOnly do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that only starts outside peak hours",
    start_window: :off_peak,
    throttle_ms: 1

  alias Heron.Migration

  @impl Migration
  def query(_run) do
    from(u in "heron_runs", where: false, select: %{id: u.id})
  end

  @impl Migration
  def migrate_batch(_records, _run), do: :ok
end
