defmodule Heron.Test.Fixtures.HandedOverThenCrashes do
  @moduledoc false

  alias Heron.Ownership

  use Heron.Migration,
    description: "Test migration whose run is given to another job mid-batch, then crashes",
    throttle_ms: 1

  @replacement_job_id 999_999

  def replacement_job_id, do: @replacement_job_id

  @impl Heron.Migration
  def query(_run), do: from(r in "heron_runs", where: r.migration_name == "handed_over_record", select: %{id: r.id})

  @impl Heron.Migration
  def migrate_batch(_records, run) do
    {:ok, _owned} = Ownership.claim_run(run.id, @replacement_job_id, 1)
    raise "crashed after the handover"
  end
end
