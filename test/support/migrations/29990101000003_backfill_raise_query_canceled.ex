defmodule Heron.Test.Migrations.BackfillRaiseQueryCanceled do
  @moduledoc false

  # Test-only migration. `:backfill` strategy so the pre-start path counts via
  # `Repo.aggregate/3`. Raises Postgrex.Error :query_canceled from query/1 —
  # the realistic shape Postgres returns when the query-level timeout fires.

  use Heron.Migration,
    strategy: :backfill,
    description: "Backfill migration whose query/1 raises :query_canceled (count-timeout shape)",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run) do
    raise %Postgrex.Error{
      postgres: %{
        code: :query_canceled,
        message: "canceling statement due to user request",
        pg_code: "57014",
        severity: "ERROR"
      }
    }
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
