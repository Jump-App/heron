defmodule Heron.Test.Migrations.Example do
  @moduledoc false

  use Heron.Migration,
    description: "Example migration that matches no records",
    owner: "someone",
    rerunnable?: true,
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run) do
    from(u in "heron_runs", where: false, select: u.id)
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
