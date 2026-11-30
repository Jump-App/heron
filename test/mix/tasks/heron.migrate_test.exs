defmodule Mix.Tasks.Heron.MigrateTest do
  use Heron.DataCase, async: true

  import ExUnit.CaptureIO

  alias Heron.Test.Fixtures.ChildOfFailing
  alias Heron.Test.Fixtures.EarlierChild
  alias Heron.Test.Fixtures.Failing
  alias Heron.Test.Fixtures.LaterParent
  alias Mix.Tasks.Heron.Migrate

  defp migrate(modules, args \\ []) do
    only = Enum.map_join(modules, ",", & &1.__migration_timestamp__())
    {output, _stderr} = with_io(:stderr, fn -> capture_io(fn -> Migrate.run(["--only", only | args]) end) end)
    output
  end

  defp position(output, module) do
    {index, _length} = :binary.match(output, "Running #{module.__migration_timestamp__()}")
    index
  end

  defp status(module) do
    case Heron.latest_run_for_timestamp(module.__migration_timestamp__()) do
      %Heron.Run{status: status} -> status
      nil -> nil
    end
  end

  test "runs a dependency before a migration with an earlier timestamp that needs it" do
    output = migrate([EarlierChild, LaterParent])

    assert status(LaterParent) == :completed
    assert status(EarlierChild) == :completed
    assert position(output, LaterParent) < position(output, EarlierChild)
  end

  test "--step counts migrations in the order they run, dependencies first" do
    migrate([EarlierChild, LaterParent], ["--step", "1"])

    assert status(LaterParent) == :completed
    assert status(EarlierChild) == nil
  end

  test "reports a migration whose dependency failed instead of running it" do
    create(Heron.Run, migration_name: "failing_test_record", migration_timestamp: "19990101000000", status: :completed)

    error =
      assert_raise Mix.Error, fn ->
        migrate([Failing, ChildOfFailing])
      end

    assert error.message =~ "#{ChildOfFailing.__migration_timestamp__()}: waiting on Failing"
    assert status(Failing) == :failed
    assert status(ChildOfFailing) == nil
  end

  test "a dry run prints structured values in its sample" do
    create(Heron.Run,
      migration_name: "structured_sample_record",
      migration_timestamp: "19990101000001",
      status: :completed,
      metadata: %{"k" => "v"}
    )

    output = migrate([Heron.Test.Fixtures.StructuredSample], ["--dry-run"])

    assert output =~ ~s(%{"k" => "v"})
    assert output =~ ~s({1, "a"})
  end

  test "refuses a misspelled option instead of running migrations" do
    assert_raise Mix.Error, ~r/Invalid options: --dryrun/, fn -> Migrate.run(["--dryrun"]) end

    assert Repo.aggregate(Heron.Run, :count) == 0
  end

  test "refuses an option missing its value" do
    assert_raise Mix.Error, ~r/Invalid options: --only/, fn -> Migrate.run(["--dry-run", "--only"]) end

    assert Repo.aggregate(Heron.Run, :count) == 0
  end

  test "refuses unexpected arguments" do
    assert_raise Mix.Error, ~r/Unexpected arguments: 19990101000000/, fn -> Migrate.run(["19990101000000"]) end

    assert Repo.aggregate(Heron.Run, :count) == 0
  end

  test "a dry run that fails makes the task fail after reporting it" do
    error =
      assert_raise Mix.Error, fn ->
        migrate([Heron.Test.Fixtures.ZeroBatch], ["--dry-run"])
      end

    assert error.message =~ "1 dry run(s) failed"
    assert error.message =~ "#{Heron.Test.Fixtures.ZeroBatch.__migration_timestamp__()}: "
  end
end
