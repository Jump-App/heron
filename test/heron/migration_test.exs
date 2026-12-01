defmodule Heron.MigrationTest do
  use ExUnit.Case, async: true

  alias Heron.Migration
  alias Heron.Test.Fixtures, as: TestMigrations

  describe "max_records_factor/0" do
    test "defaults to 10 when the option is omitted" do
      assert TestMigrations.Noop.max_records_factor() == 10
    end

    test "returns the value set via the :max_records_factor option" do
      assert TestMigrations.RunawayBackfill.max_records_factor() == 2
    end

    test "returns nil when the check is disabled" do
      assert is_nil(TestMigrations.RunawayUnbounded.max_records_factor())
    end
  end

  describe "owner/0" do
    test "defaults to nil when the option is omitted" do
      assert is_nil(TestMigrations.Noop.owner())
    end

    test "returns the value set via the :owner option" do
      assert Heron.Test.Migrations.Example.owner() == "someone"
    end

    test "raises when :owner is not a string" do
      assert_raise ArgumentError, ~r/:owner must be a string or nil/, fn ->
        compile_migration("AtomOwner", "owner: :someone", "")
      end
    end
  end

  describe "batches_to_verify/0" do
    test "defaults to nil when the option is omitted" do
      assert is_nil(TestMigrations.Noop.batches_to_verify())
    end

    test "returns the value set via the :batches_to_verify option" do
      assert TestMigrations.Verifying.batches_to_verify() == 2
    end
  end

  describe "verify/1 opt-in" do
    defp compile_migration(name, use_opts, body) do
      Code.compile_string(
        """
        defmodule Heron.Test.Fixtures.#{name} do
          use Heron.Migration,
            description: "compile-time check",
            #{use_opts}

          def query(_run), do: from(u in "heron_runs", where: false, select: %{id: u.id})
          def migrate_batch(_records, _run), do: :ok
          #{body}
        end
        """,
        "19700101999999_#{Macro.underscore(name)}.ex"
      )
    end

    test "raises when verify/1 is implemented without :batches_to_verify" do
      assert_raise ArgumentError, ~r/does not set :batches_to_verify/, fn ->
        compile_migration("VerifyWithoutOpt", "batch_size: 1", "def verify(_ids), do: :ok")
      end
    end

    test "raises when :batches_to_verify is set without verify/1" do
      assert_raise ArgumentError, ~r/does not implement verify\/1/, fn ->
        compile_migration("OptWithoutVerify", "batches_to_verify: 3", "")
      end
    end

    test "accepts a computed batches_to_verify/0 at compile time and checks it when the migration runs" do
      [{module, _}] =
        Code.compile_string(
          """
          defmodule Heron.Test.Unregistered.ComputedVerifyWithoutVerify do
            use Heron.Migration, description: "compile-time check"
            def query(_run), do: from(u in "heron_runs", where: false, select: %{id: u.id})
            def migrate_batch(_records, _run), do: :ok
            def batches_to_verify, do: Enum.max([1, 0])
          end
          """,
          "19700101999998_computed_verify_without_verify.ex"
        )

      assert Migration.validate_settings(module) == {:error, {:missing_verify, 1}}
    end

    test "raises when :batches_to_verify is not a positive integer" do
      assert_raise ArgumentError, ~r/must be a positive integer or nil/, fn ->
        compile_migration("ZeroVerify", "batches_to_verify: 0", "def verify(_ids), do: :ok")
      end
    end
  end

  describe "reversible?/1" do
    test "is true when both reverse_query/1 and reverse_batch/2 are implemented" do
      assert Migration.reversible?(TestMigrations.Reversible)
    end

    test "is false when the reverse callbacks are absent" do
      refute Migration.reversible?(TestMigrations.Noop)
    end
  end
end

defmodule Heron.MigrationWrapperTest do
  use Heron.DataCase, async: true

  alias Heron.Test.Fixtures.Owned

  test "a wrapper macro keeps the timestamp of the file that uses it" do
    assert Owned.__migration_timestamp__() == "19700101000060"
  end

  test "a wrapper macro can add its own callbacks" do
    assert Owned.team() == :core
    assert Owned.description() == "Test migration defined through a wrapper macro"
  end

  test "a wrapped migration is registered and runs" do
    assert Heron.Registry.migration?(Owned)
    assert {:ok, %Heron.Run{}} = Heron.start_migration(Owned)
  end
end
