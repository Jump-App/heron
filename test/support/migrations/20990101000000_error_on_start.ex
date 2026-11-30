defmodule Heron.Test.Migrations.ErrorOnStart do
  @moduledoc false

  use Heron.Migration,
    description: "Raises in total_count/0, so starting it fails",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run) do
    from(u in "heron_runs", where: false, select: u.id)
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok

  @impl Heron.Migration
  def total_count do
    raise RuntimeError, "deliberate total_count failure for tests"
  end
end
