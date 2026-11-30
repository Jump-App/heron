defmodule Heron.Test.Fixtures.SlowBeforeRun do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose before_run takes a while",
    throttle_ms: 1

  @impl Heron.Migration
  def before_run(run) do
    Process.sleep(150)

    if pid = Process.whereis(:heron_slow_before_run_test) do
      send(pid, {:before_run, run.updated_at, Heron.get_run(run.id).updated_at})
    end

    :ok
  end

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", where: false, select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
