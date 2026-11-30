defmodule Heron.MixedDependenciesTest do
  use Heron.DataCase, async: true

  alias Heron.Test.Fixtures.MixedDeps

  test "refuses to start, naming both problems" do
    assert {:error, {:invalid_dependencies, messages}} = Heron.begin_migration(MixedDeps)

    assert Enum.any?(messages, &(&1 =~ "42"))
    assert Enum.any?(messages, &(&1 =~ "DoesNotExist is not a known module"))
  end

  test "is listed with its dependencies marked invalid" do
    migration = Enum.find(Heron.list_migrations(), &(&1.module == MixedDeps))

    assert length(migration.dependencies) == 2
    assert Enum.all?(migration.dependencies, &(&1.known == false))
    refute migration.startable
  end
end
