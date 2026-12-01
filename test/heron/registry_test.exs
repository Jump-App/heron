defmodule Heron.RegistryTest do
  use Heron.DataCase, async: false

  alias Heron.Registry
  alias Heron.Test.Fixtures.Noop
  alias Heron.Test.Migrations.Example

  describe "list/0 with require_owner?" do
    setup do
      Application.put_env(:heron, :require_owner?, true)
      on_exit(fn -> Application.delete_env(:heron, :require_owner?) end)
    end

    test "counts a migration without an owner/0 callback as missing its owner" do
      [{module, _}] =
        Code.compile_string("defmodule Heron.RegistryTest.NoOwnerCallback, do: def(__migration_timestamp__, do: \"1\")")

      assert_raise Heron.MissingOwnerError, fn -> Registry.ensure_owners!([{module, "1"}], true) end
    end

    test "leaves a migration whose owner/0 raises for the listing to mark broken" do
      [{module, _}] =
        Code.compile_string("defmodule Heron.RegistryTest.RaisingOwner, do: def(owner, do: raise(\"owner exploded\"))")

      assert Registry.ensure_owners!([{module, "1"}], true) == [{module, "1"}]
    end

    test "raises, naming the migrations without an owner" do
      error = assert_raise Heron.MissingOwnerError, fn -> Registry.list() end

      assert Noop in error.modules
      refute Example in error.modules
    end
  end

  describe "list/0" do
    test "returns migration modules sorted by timestamp" do
      migrations = Registry.list()

      refute Enum.empty?(migrations)

      assert Enum.any?(migrations, fn {_mod, ts} -> ts == "20260303120000" end)
    end

    test "modules are sorted by timestamp ascending" do
      timestamps = Enum.map(Registry.list(), fn {_mod, ts} -> ts end)

      assert timestamps == Enum.sort(timestamps)
    end

    test "includes migrations from every configured namespace" do
      modules = Enum.map(Registry.list(), fn {mod, _} -> mod end)

      assert Example in modules
      assert Noop in modules
    end

    test "excludes modules outside the configured namespaces" do
      put_heron_env(:namespaces, [Heron.Test.Migrations])

      modules = Enum.map(Registry.list(), fn {mod, _} -> mod end)

      assert Example in modules
      refute Noop in modules
    end

    test "has no duplicate timestamps across production migrations" do
      timestamps = Enum.map(Registry.list(), fn {_mod, ts} -> ts end)

      assert timestamps == Enum.uniq(timestamps)
    end
  end

  describe "ensure_no_duplicate_timestamps!/1" do
    test "returns the list unchanged when timestamps are unique" do
      entries = [{Example, "20260101000000"}, {Noop, "20260102000000"}]

      assert Registry.ensure_no_duplicate_timestamps!(entries) == entries
    end

    test "raises DuplicateTimestampError naming both modules and the timestamp" do
      entries = [{Example, "20260303120000"}, {Noop, "20260303120000"}]

      error =
        assert_raise Heron.DuplicateTimestampError, fn ->
          Registry.ensure_no_duplicate_timestamps!(entries)
        end

      message = Exception.message(error)
      assert message =~ "20260303120000"
      assert message =~ "Example"
      assert message =~ "Noop"
    end
  end

  describe "get_by_timestamp/1" do
    test "returns the module for a known timestamp" do
      {module, timestamp} = Registry.get_by_timestamp("20260303120000")

      assert module == Example
      assert timestamp == "20260303120000"
    end

    test "returns nil for unknown timestamp" do
      assert Registry.get_by_timestamp("99990101000000") == nil
    end
  end

  describe "migration?/1" do
    test "returns true for migrations in configured namespaces" do
      assert Registry.migration?(Example)
      assert Registry.migration?(Noop)
    end

    test "returns false for non-migration modules" do
      refute Registry.migration?(Heron)
      refute Registry.migration?(Heron.Test.Fixtures.NotARealMigration)
    end

    test "returns false for non-Elixir atoms without crashing" do
      refute Registry.migration?(:lists)
      refute Registry.migration?(:not_a_module)
    end
  end
end
