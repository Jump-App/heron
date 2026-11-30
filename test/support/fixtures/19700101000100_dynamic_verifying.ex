defmodule Heron.Test.Fixtures.DynamicVerifying do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration whose batches_to_verify is computed",
    batch_size: 1,
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run),
    do: from(r in "heron_runs", where: r.migration_name == "dynamic_verifying_record", select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok

  @impl Heron.Migration
  def batches_to_verify, do: Enum.max([1, 0])

  @impl Heron.Migration
  def verify(_records) do
    send(self(), :verified)
    :ok
  end
end
