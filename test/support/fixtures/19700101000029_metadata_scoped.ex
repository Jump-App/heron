defmodule Heron.Test.Fixtures.MetadataScoped do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that scopes query execution from run metadata",
    throttle_ms: 1

  @impl Heron.Migration
  def query(run) do
    target_name = get_in(run.metadata || %{}, ["target_name"])

    from(r in "heron_runs",
      where: r.migration_name == ^target_name,
      select: %{id: r.id}
    )
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
