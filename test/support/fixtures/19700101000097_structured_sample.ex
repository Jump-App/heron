defmodule Heron.Test.Fixtures.StructuredSample do
  @moduledoc false

  use Heron.Migration, description: "Test migration whose records hold a map and a row"

  @impl Heron.Migration
  def query(_run) do
    from(r in "heron_runs",
      where: r.migration_name == "structured_sample_record",
      select: %{id: r.id, metadata: r.metadata, pair: fragment("ROW(1, 'a')")}
    )
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
