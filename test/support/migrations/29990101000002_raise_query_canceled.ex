defmodule Heron.Test.Migrations.RaiseQueryCanceled do
  @moduledoc false

  # Test-only migration. Raises Postgrex.Error with :query_canceled (SQLSTATE
  # 57014) — the realistic shape Postgres returns when Repo.all/2's query-level
  # timeout fires.

  use Heron.Migration,
    description: "Raises Postgrex.Error with :query_canceled (the realistic timeout shape)",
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
