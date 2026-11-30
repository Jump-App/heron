defmodule Heron.Test.Fixtures.PausingSkip do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose skip check waits for the test process",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", where: false, select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok

  @impl Heron.Migration
  def skip? do
    case Application.get_env(:heron, :pause_skip) do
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
