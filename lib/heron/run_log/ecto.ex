defmodule Heron.RunLog.Ecto do
  @moduledoc """
  The default `Heron.RunLog`: stores entries as `Heron.LogEntry` rows.
  """

  @behaviour Heron.RunLog

  import Ecto.Query

  alias Heron.Config
  alias Heron.LogEntry
  alias Heron.Run

  @impl Heron.RunLog
  def log(%Run{} = run, level, message) when level in [:info, :warning, :error] do
    %LogEntry{}
    |> LogEntry.changeset(%{run_id: run.id, level: level, message: message})
    |> Config.repo().insert()
  end

  @impl Heron.RunLog
  def list(%Run{} = run, limit) do
    from(e in LogEntry,
      where: e.run_id == ^run.id,
      order_by: [desc: e.inserted_at, desc: e.id],
      limit: ^limit
    )
    |> Config.repo().all()
    |> Enum.reverse()
  end
end
