defmodule Heron.Test.OwnedMigration do
  @moduledoc false

  @callback owner() :: String.t() | nil

  defmacro __using__(opts) do
    {owner, opts} = Keyword.pop(opts, :owner)

    quote do
      use Heron.Migration, unquote(opts)

      @behaviour Heron.Test.OwnedMigration

      @impl Heron.Test.OwnedMigration
      def owner, do: unquote(owner)
    end
  end
end
