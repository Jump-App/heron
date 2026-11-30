defmodule Heron.Util do
  @moduledoc false

  @spec exported?(module(), atom(), non_neg_integer()) :: boolean()
  def exported?(module, function, arity) when is_atom(module) do
    Code.ensure_loaded?(module) and function_exported?(module, function, arity)
  end

  def exported?(_module, _function, _arity), do: false

  @spec callback?(module(), atom()) :: boolean()
  def callback?(module, predicate), do: exported?(module, predicate, 0) and apply(module, predicate, []) == true

  @spec short_name(module()) :: String.t()
  def short_name(module), do: module |> Module.split() |> List.last()
end
