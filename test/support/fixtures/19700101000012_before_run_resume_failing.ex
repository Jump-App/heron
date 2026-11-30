defmodule Heron.Test.Fixtures.BeforeRunResumeFailing do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that fails during before_run only when resumed",
    throttle_ms: 1

  alias Heron.Migration

  @impl Migration
  def before_run(run) do
    if Map.get(run.metadata || %{}, "resume", false) do
      {:error, "resume setup blew up"}
    else
      :ok
    end
  end

  @impl Migration
  def query(_run) do
    from(u in "heron_runs", where: false, select: %{id: u.id})
  end

  @impl Migration
  def migrate_batch(_records, _run), do: :ok
end
