defmodule Heron.Test.Fixtures.AfterRunRaising do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that raises during after_run",
    throttle_ms: 1

  alias Heron.Migration

  @impl Migration
  def query(_run) do
    from(u in "heron_runs", where: false, select: %{id: u.id})
  end

  @impl Migration
  def migrate_batch(_records, _run), do: :ok

  @impl Migration
  def after_run(_run), do: raise("after run crashed")
end
