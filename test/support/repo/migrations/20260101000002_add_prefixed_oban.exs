defmodule Heron.TestRepo.Migrations.AddPrefixedOban do
  use Ecto.Migration

  def up, do: Oban.Migration.up(prefix: "heron_oban")
  def down, do: Oban.Migration.down(prefix: "heron_oban", version: 1)
end
