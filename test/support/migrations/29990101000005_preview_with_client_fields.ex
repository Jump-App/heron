defmodule Heron.Test.Migrations.PreviewWithClientFields do
  @moduledoc false

  use Heron.Migration,
    description: "Selects an ID alongside free-text columns that may hold client data",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run) do
    from(r in "heron_runs",
      where: r.migration_name == "preview_client_fields_record",
      select: %{id: r.id, migration_name: r.migration_name, error_message: r.error_message}
    )
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
