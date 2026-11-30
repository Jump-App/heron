defmodule Heron.Test.Fixtures.PausingDryRun do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose dry run waits for the test process",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", where: false, select: r.id)

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok

  @impl Heron.Migration
  def dry_run_total_count(_run) do
    case Application.get_env(:heron, :pause_dry_run) do
      pid when is_pid(pid) ->
        send(pid, {:paused, self()})

        receive do
          :go -> 0
        end

      nil ->
        0
    end
  end
end
