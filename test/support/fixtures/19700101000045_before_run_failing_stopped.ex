defmodule Heron.Test.Fixtures.BeforeRunFailingStopped do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose before_run/1 stops the run and then fails",
    batch_size: 1,
    throttle_ms: 1

  alias Heron.Migration

  @impl Migration
  def query(_run) do
    from(r in "heron_runs", select: %{id: r.id})
  end

  @impl Migration
  def migrate_batch(_records, _run), do: :ok

  @impl Migration
  def before_run(run) do
    {:ok, _stopped} = Heron.stop_run(run)
    {:error, "before_run blew up"}
  end
end
