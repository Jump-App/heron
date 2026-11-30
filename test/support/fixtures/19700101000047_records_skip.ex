defmodule Heron.Test.Fixtures.RecordsSkip do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that records whether skip?/0 executed",
    batch_size: 1,
    throttle_ms: 1

  alias Heron.Migration

  @impl Migration
  def skip? do
    :persistent_term.put({__MODULE__, self()}, :skip_called)
    true
  end

  @impl Migration
  def query(_run) do
    from(r in "heron_runs", where: false, select: %{id: r.id})
  end

  @impl Migration
  def migrate_batch(_records, _run), do: :ok
end
