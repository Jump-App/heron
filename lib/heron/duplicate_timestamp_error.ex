defmodule Heron.DuplicateTimestampError do
  @moduledoc "Raised when two migrations share a filename timestamp."

  defexception [:timestamp, :modules]

  @impl Exception
  def message(%{timestamp: timestamp, modules: modules}) do
    names = Enum.map_join(modules, ", ", &inspect/1)

    "data migration timestamp #{timestamp} is duplicated across: #{names}. " <>
      "Each migration must have a unique YYYYMMDDHHMMSS_ filename prefix."
  end
end
