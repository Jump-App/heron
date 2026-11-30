defmodule Heron.Sample do
  @moduledoc false

  @doc "The columns to show for a sample record, `:id` first, without schema metadata or unloaded associations."
  @spec columns(map()) :: [atom()]
  def columns(record) when is_map(record) do
    record
    |> Map.to_list()
    |> Enum.reject(fn {key, value} ->
      key in [:__struct__, :__meta__] or match?(%Ecto.Association.NotLoaded{}, value)
    end)
    |> Enum.map(fn {key, _value} -> key end)
    |> Enum.sort_by(&if(&1 == :id, do: {0, ""}, else: {1, to_string(&1)}))
  end

  @doc """
  A value as text. A schemaless query returns a uuid column as 16 raw bytes, shown as the UUID; any
  other binary that isn't printable text is shown as hex, as Postgres shows `bytea`.
  """
  @spec text(term()) :: String.t()
  def text(value) when is_binary(value) do
    cond do
      String.printable?(value) -> value
      byte_size(value) == 16 -> value |> Ecto.UUID.load() |> elem(1)
      true -> "\\x" <> Base.encode16(value, case: :lower)
    end
  end

  def text(value) when is_number(value) or is_atom(value), do: to_string(value)

  def text(%_{} = value), do: if(String.Chars.impl_for(value), do: to_string(value), else: inspect(value, limit: 5))

  def text(value), do: inspect(value, limit: 5)
end
