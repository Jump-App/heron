defmodule Heron.TestRepo.Migrations.AddHeron do
  use Ecto.Migration

  def up, do: Heron.Tables.up()
  def down, do: Heron.Tables.down()
end
