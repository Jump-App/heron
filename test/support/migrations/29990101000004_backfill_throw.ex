defmodule Heron.Test.Migrations.BackfillThrow do
  @moduledoc false

  # `:backfill`, so the pre-start count runs `query/1`. It throws rather than raises, which
  # exercises the `:exit`/`:throw` catch clauses around the count.

  use Heron.Migration,
    strategy: :backfill,
    description: "Backfill migration whose query/1 throws",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: throw(:deliberate_throw)

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
