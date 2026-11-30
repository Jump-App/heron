defmodule Heron.Test.Fixtures.CursorWithOrderBy do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose cursor query illegally specifies its own order_by",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run) do
    from(r in "heron_runs",
      where: r.migration_name == "cursor_order_by_record",
      order_by: [asc: r.migration_name],
      select: %{id: r.id}
    )
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
