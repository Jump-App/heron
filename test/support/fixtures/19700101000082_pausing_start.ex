defmodule Heron.Test.Fixtures.PausingStart do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose start waits for the test process after reading its runs",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", where: false, select: r.id)

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok

  @impl Heron.Migration
  def rerunnable? do
    case Application.get_env(:heron, :pause_start) do
      pid when is_pid(pid) ->
        send(pid, {:paused, self()})

        receive do
          :go -> false
        end

      nil ->
        false
    end
  end
end
