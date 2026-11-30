defmodule Heron.Test.Migrations.RaiseInQuery do
  @moduledoc false

  use Heron.Migration,
    description: "Raises a timeout-shaped DBConnection.ConnectionError from query/1",
    throttle_ms: 1

  @impl Heron.Migration
  def query(_run) do
    raise %DBConnection.ConnectionError{
      message: "tcp recv: closed (the connection was closed by the pool, possibly due to a timeout)",
      reason: :timeout,
      severity: :error
    }
  end

  @impl Heron.Migration
  def migrate_batch(_records, _run), do: :ok
end
