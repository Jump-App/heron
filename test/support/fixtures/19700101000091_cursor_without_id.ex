defmodule Heron.Test.Fixtures.CursorWithoutId do
  @moduledoc false

  use Heron.Migration,
    description: "Test cursor migration whose query doesn't select an id",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run) do
    from(r in "heron_runs", where: r.migration_name == "cursor_without_id_record", select: %{name: r.migration_name})
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: raise("the batch ran")
end
