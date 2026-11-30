defmodule Heron.ErrorShape do
  @moduledoc """
  Classifies a migration failure without carrying any record data.

  A migration's error term is unconstrained, so a message built from it may contain record values:
  a changeset inspects its data and changes, and a Postgres constraint violation quotes the
  conflicting values. The classification stored in `Heron.Run`'s `error` field holds only structural
  information (an error kind, a constraint name, a hook) and how many records the run had processed,
  never a record or its id, so it is safe to send to notifiers that leave your system.
  """

  @type t :: %{optional(String.t()) => String.t() | non_neg_integer()}

  @doc """
  Classifies an error term.

  `opts` accepts `:at_record` (how many records the run had processed) and `:hook` (the lifecycle
  callback that failed, when it was not the batch itself).
  """
  @spec build(term(), keyword()) :: t()
  def build(reason, opts \\ []) do
    %{"kind" => kind(reason)}
    |> put_optional("hook", opts[:hook])
    |> put_optional("at_record", opts[:at_record])
  end

  @doc "A short, data-free description of an error term's kind."
  @spec kind(term()) :: String.t()
  def kind({%Postgrex.Error{} = error, _stacktrace}), do: kind(error)
  def kind({%DBConnection.ConnectionError{} = error, _stacktrace}), do: kind(error)

  def kind(%Postgrex.Error{postgres: %{code: code, constraint: constraint}}) when is_binary(constraint),
    do: "postgres[#{code}:#{constraint}]"

  def kind(%Postgrex.Error{postgres: %{code: code}}), do: "postgres[#{code}]"
  def kind(%Postgrex.Error{}), do: "postgres"
  def kind(%DBConnection.ConnectionError{reason: reason}), do: "db_connection[#{reason}]"

  def kind({:error, reason}), do: kind(reason)
  def kind(%Ecto.Changeset{errors: errors}), do: "changeset[#{Enum.map_join(errors, ",", &elem(&1, 0))}]"
  def kind(%{__exception__: true} = exception), do: inspect(exception.__struct__)
  def kind(reason) when is_atom(reason), do: Atom.to_string(reason)
  def kind(reason) when is_binary(reason), do: "string"
  def kind(reason) when is_tuple(reason) and tuple_size(reason) > 0, do: reason |> elem(0) |> kind()
  def kind(reason) when is_map(reason), do: "map"
  def kind(reason) when is_list(reason), do: "list"
  def kind(_reason), do: "unknown"

  defp put_optional(shape, _key, nil), do: shape
  defp put_optional(shape, key, value) when is_atom(value), do: Map.put(shape, key, Atom.to_string(value))
  defp put_optional(shape, key, value), do: Map.put(shape, key, value)
end
