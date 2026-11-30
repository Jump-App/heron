defmodule Heron.Test.Fixtures.Transactional do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that runs in a transaction",
    throttle_ms: 1

  alias Heron.Migration

  @impl Migration
  def batch_transaction?, do: true

  @impl Migration
  def query(_run) do
    from(r in "heron_runs",
      where: r.migration_name == "transactional_test_record",
      select: %{id: r.id}
    )
  end

  @impl Migration
  def migrate_batch(_records, _run), do: :ok
end
