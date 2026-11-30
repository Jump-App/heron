defmodule Mix.Tasks.Heron.Gen.MigrationTest do
  # Compiling a generated migration loads it into a registered namespace for the whole VM.
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Mix.Tasks.Heron.Gen.Migration

  @moduletag :tmp_dir

  defp generate(tmp_dir, args) do
    lib = Path.join(tmp_dir, "lib")
    test = Path.join(tmp_dir, "test")
    capture_io(fn -> Migration.run(args ++ ["--path", lib, "--test-path", test]) end)
    [migration] = lib |> File.ls!() |> Enum.map(&Path.join(lib, &1))
    [test_file] = test |> File.ls!() |> Enum.map(&Path.join(test, &1))
    [migration, test_file]
  end

  test "creates a migration and its test named with a timestamp", %{tmp_dir: tmp_dir} do
    [migration, test] = generate(tmp_dir, ["backfill_things"])

    assert Path.basename(migration) =~ ~r/^\d{14}_backfill_things\.ex$/
    assert Path.basename(test) =~ ~r/^\d{14}_backfill_things_test\.exs$/
    assert File.read!(migration) =~ "defmodule Heron.Test.Migrations.BackfillThings do"
  end

  test "puts the test under test/ in the namespace's directory by default", %{tmp_dir: tmp_dir} do
    File.cd!(tmp_dir, fn ->
      capture_io(fn -> Migration.run(["backfill_defaults"]) end)

      assert [_migration] = Path.wildcard("lib/heron/test/migrations/*_backfill_defaults.ex")
      assert [_test] = Path.wildcard("test/heron/test/migrations/*_backfill_defaults_test.exs")
    end)
  end

  test "generates a migration that compiles", %{tmp_dir: tmp_dir} do
    [migration, _test] = generate(tmp_dir, ["compiles_cleanly"])

    [{module, _}] = Code.compile_string(File.read!(migration), migration)

    on_exit(fn ->
      :code.purge(module)
      :code.delete(module)
    end)

    assert module.description() =~ "TODO"
    assert module.__migration_timestamp__() == migration |> Path.basename() |> binary_part(0, 14)
  end

  test "declares dependencies by short name", %{tmp_dir: tmp_dir} do
    [migration, _test] = generate(tmp_dir, ["after_noop", "--deps", "Noop"])

    assert File.read!(migration) =~ "Heron.Test.Fixtures.Noop"
  end

  test "gives two migrations generated in the same second different timestamps", %{tmp_dir: tmp_dir} do
    [first, _] = generate(Path.join(tmp_dir, "a"), ["first_thing"])
    lib = Path.dirname(first)
    test = Path.join(tmp_dir, "test-b")

    capture_io(fn -> Migration.run(["second_thing", "--path", lib, "--test-path", test]) end)

    timestamps = lib |> File.ls!() |> Enum.map(&binary_part(&1, 0, 14))
    assert length(Enum.uniq(timestamps)) == 2
  end

  test "rejects a name that already has a migration", %{tmp_dir: tmp_dir} do
    [migration, _] = generate(tmp_dir, ["repeated"])
    lib = Path.dirname(migration)

    assert_raise Mix.Error, ~r/A migration named repeated already exists/, fn ->
      capture_io(fn -> Migration.run(["repeated", "--path", lib, "--test-path", Path.join(tmp_dir, "t2")]) end)
    end
  end

  test "skips timestamps a migration in another namespace already uses", %{tmp_dir: tmp_dir} do
    File.cd!(tmp_dir, fn ->
      other = "lib/heron/test/fixtures"
      File.mkdir_p!(other)
      now = DateTime.truncate(DateTime.utc_now(), :second)

      taken =
        for offset <- 0..5 do
          timestamp = now |> DateTime.add(offset) |> Calendar.strftime("%Y%m%d%H%M%S")
          File.write!(Path.join(other, "#{timestamp}_taken_#{offset}.ex"), "")
          timestamp
        end

      capture_io(fn -> Migration.run(["fresh_thing"]) end)

      [generated] = Path.wildcard("lib/heron/test/migrations/*_fresh_thing.ex")
      refute binary_part(Path.basename(generated), 0, 14) in taken
    end)
  end

  test "rejects a name that a migration in another namespace already has", %{tmp_dir: tmp_dir} do
    assert_raise Mix.Error, ~r/A migration named noop already exists: Heron.Test.Fixtures.Noop/, fn ->
      generate(tmp_dir, ["noop"])
    end
  end

  test "rejects unknown dependencies", %{tmp_dir: tmp_dir} do
    assert_raise Mix.Error, ~r/Unknown migration dependency "Missing"/, fn ->
      generate(tmp_dir, ["after_missing", "--deps", "Missing"])
    end
  end

  test "rejects names that are not snake_case", %{tmp_dir: tmp_dir} do
    assert_raise Mix.Error, ~r/snake_case/, fn -> generate(tmp_dir, ["BadName"]) end
  end

  test "refuses an unknown option without writing anything", %{tmp_dir: tmp_dir} do
    assert_raise Mix.Error, ~r/Invalid options: --dep/, fn ->
      Migration.run(["backfill_things", "--dep", "Noop", "--path", tmp_dir, "--test-path", tmp_dir])
    end

    assert File.ls!(tmp_dir) == []
  end
end
