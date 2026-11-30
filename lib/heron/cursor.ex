defmodule Heron.Cursor do
  @moduledoc false

  # The cursor is the last processed id as JSON, so an integer id (`123`) and a text id that looks like
  # one (`"001"`) come back as the type they were. A schemaless query returns a uuid column as its 16
  # raw bytes, which JSON can't hold, so a binary that isn't printable text is stored base64-encoded
  # and decoded back to the same bytes.

  @spec encode(integer() | binary()) :: String.t()
  def encode(id) when is_binary(id) do
    if String.printable?(id), do: Jason.encode!(id), else: Jason.encode!(%{"b64" => Base.encode64(id)})
  end

  def encode(id), do: Jason.encode!(id)

  @spec decode!(String.t()) :: integer() | binary()
  def decode!(cursor) do
    with {:ok, decoded} <- Jason.decode(cursor),
         {:ok, id} <- id(decoded) do
      id
    else
      _invalid -> raise ArgumentError, "the run's cursor #{inspect(cursor)} isn't one Heron wrote"
    end
  end

  defp id(id) when is_integer(id) or is_binary(id), do: {:ok, id}
  defp id(%{"b64" => encoded}) when is_binary(encoded), do: Base.decode64(encoded)
  defp id(_decoded), do: :error
end
