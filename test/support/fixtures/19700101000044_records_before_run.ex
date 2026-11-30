defmodule Heron.Test.Fixtures.RecordsBeforeRun do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that records whether before_run/1 executed",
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
  def before_run(run) do
    :persistent_term.put({__MODULE__, run.id}, :before_run_ran)
    :ok
  end
end
