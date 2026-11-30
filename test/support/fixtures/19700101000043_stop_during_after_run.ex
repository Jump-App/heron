defmodule Heron.Test.Fixtures.StopDuringAfterRun do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose run is stopped before after_run/1 would run",
    batch_size: 1,
    throttle_ms: 1

  alias Heron.Migration

  @impl Migration
  def query(_run) do
    from(r in "heron_runs", where: false, select: %{id: r.id})
  end

  @impl Migration
  def migrate_batch(_records, _run), do: :ok

  @impl Migration
  def after_run(run) do
    :persistent_term.put({__MODULE__, run.id}, :after_run_ran)
    :ok
  end
end
