defmodule Heron.Test.Migrations.SlowQuery do
  @moduledoc false

  use Heron.Migration,
    description: "Runs a query that sleeps before returning",
    query_timeout_ms: 50,
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run) do
    from(r in fragment("SELECT 1 AS id, pg_sleep(0.5)"), select: %{id: r.id})
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
