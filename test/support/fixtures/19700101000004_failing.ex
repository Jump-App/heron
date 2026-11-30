defmodule Heron.Test.Fixtures.Failing do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that always fails",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run) do
    from(r in "heron_runs",
      where: r.migration_name == "failing_test_record",
      select: %{id: r.id}
    )
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: {:error, "something broke"}
end
