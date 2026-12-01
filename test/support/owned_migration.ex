defmodule Heron.Test.OwnedMigration do
  @moduledoc false

  @callback team() :: atom()

  defmacro __using__(opts) do
    {team, opts} = Keyword.pop(opts, :team)

    quote do
      use Heron.Migration, unquote(opts)

      @behaviour Heron.Test.OwnedMigration

      @impl Heron.Test.OwnedMigration
      def team, do: unquote(team)
    end
  end
end
