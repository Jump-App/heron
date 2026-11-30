defmodule Heron.Test.Fixtures.BeforeRunFailing do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that fails during before_run",
    throttle_ms: 1

  alias Heron.Migration

  @impl Migration
  def before_run(_run), do: {:error, "setup blew up"}

  @impl Migration
  def query(_run) do
    from(u in "heron_runs", where: false, select: %{id: u.id})
  end

  @impl Migration
  def migrate_batch(_records, _run), do: :ok
end
