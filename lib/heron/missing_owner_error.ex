defmodule Heron.MissingOwnerError do
  @moduledoc "Raised when `require_owner?` is set and migrations don't set `:owner`."

  defexception [:modules]

  @impl Exception
  def message(%{modules: modules}) do
    "data migrations must set :owner (require_owner? is on), but these don't: " <>
      Enum.map_join(modules, ", ", &inspect/1)
  end
end
