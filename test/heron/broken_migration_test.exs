defmodule Heron.BrokenMigrationTest do
  use Heron.DataCase, async: true

  import ExUnit.CaptureIO
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Heron.Test.Fixtures.Noop
  alias Heron.Test.Fixtures.RaisingSkip

  @endpoint Heron.Test.Endpoint

  test "lists a migration whose callback raises as broken, alongside the others" do
    migrations = Heron.list_migrations()

    assert %{broken: "skip check exploded", startable: false} = Enum.find(migrations, &(&1.module == RaisingSkip))
    assert %{broken: nil} = Enum.find(migrations, &(&1.module == Noop))
  end

  test "the dashboard shows the broken migration's error" do
    {:ok, view, _html} = live(build_conn(), "/open?status=failed")

    selector = "[data-qa='heron-migration-#{RaisingSkip.__migration_timestamp__()}']"
    assert has_element?(view, selector, "Broken")
    assert has_element?(view, selector <> " [data-qa='heron-broken']", "skip check exploded")
    refute has_element?(view, selector <> " button", "Dry run")
  end

  test "mix heron.status reports it as broken" do
    {output, errors} = with_io(:stderr, fn -> capture_io(fn -> Mix.Tasks.Heron.Status.run([]) end) end)

    assert output =~ ~r/broken\s+\| #{RaisingSkip.__migration_timestamp__()}/
    assert errors =~ "can't load: skip check exploded"
  end
end

defmodule Heron.BrokenDependenciesTest do
  # Compiles a broken migration into a registered namespace, which every other test would see.
  use Heron.DataCase, async: false

  alias Heron.Test.Fixtures.Reversible

  setup_all do
    source = """
    defmodule Heron.Test.Fixtures.RaisingDependencies do
      use Heron.Migration, description: "Test migration whose dependencies raise"
      def query(_run), do: nil
      def migrate_batch(_records, _run), do: :ok
      def dependencies, do: raise("dependencies exploded")
    end
    """

    [{module, _}] = Code.compile_string(source, "19700101000089_raising_dependencies.ex")

    on_exit(fn ->
      :code.delete(module)
      :code.purge(module)
    end)

    %{broken_module: module}
  end

  test "lists the migration as broken", %{broken_module: broken_module} do
    assert %{broken: "dependencies/0 failed: dependencies exploded"} =
             Enum.find(Heron.list_migrations(), &(&1.module == broken_module))
  end

  test "refuses a revert it can't rule out depending on" do
    Repo.query!("CREATE TABLE datamigration_reversible_records (id integer PRIMARY KEY, processed boolean)")
    {:ok, run} = Heron.start_migration(Reversible)
    :ok = Heron.Runner.run(Reversible, run)

    assert Heron.begin_migration(Reversible, direction: :reverse) ==
             {:error, {:dependencies_unreadable, ["RaisingDependencies"]}}
  end
end

defmodule Heron.PartlyUnknownDependenciesTest do
  # Compiles a migration into a registered namespace, which every other test would see.
  use Heron.DataCase, async: false

  alias Heron.Test.Fixtures.Reversible

  setup_all do
    source = """
    defmodule Heron.Test.Fixtures.PartlyUnknownDependencies do
      use Heron.Migration, description: "Test migration depending on Reversible and on a missing module"
      def query(_run), do: nil
      def migrate_batch(_records, _run), do: :ok
      def reverse_query(_run), do: nil
      def reverse_batch(_records, _run), do: :ok
      def dependencies, do: [Heron.Test.Fixtures.Reversible, Heron.Test.DoesNotExist]
    end
    """

    [{module, _}] = Code.compile_string(source, "19700101000092_partly_unknown_dependencies.ex")

    on_exit(fn ->
      :code.delete(module)
      :code.purge(module)
    end)

    %{child: module}
  end

  test "an applied dependent with an unknown dependency still blocks reverting the one it names", %{child: child} do
    Repo.query!("CREATE TABLE datamigration_reversible_records (id integer PRIMARY KEY, processed boolean)")
    {:ok, run} = Heron.start_migration(Reversible)
    :ok = Heron.Runner.run(Reversible, run)

    create(Heron.Run,
      migration_name: "PartlyUnknownDependencies",
      migration_timestamp: child.__migration_timestamp__(),
      status: :completed,
      direction: :forward
    )

    assert Heron.begin_migration(Reversible, direction: :reverse) ==
             {:error, {:dependents_not_reverted, ["PartlyUnknownDependencies"]}}
  end
end

defmodule Heron.RaisingListingCallbacksTest do
  # Compiles broken migrations into a registered namespace, which every other test would see.
  use Heron.DataCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Heron.Test.Fixtures.Noop

  @endpoint Heron.Test.Endpoint

  setup_all do
    sources = [
      {"19700101000093_raising_description.ex",
       """
       defmodule Heron.Test.Fixtures.RaisingDescription do
         use Heron.Migration, description: "unused"
         def query(_run), do: nil
         def migrate_batch(_records, _run), do: :ok
         def description, do: raise("description exploded")
       end
       """},
      {"19700101000094_raising_start_window.ex",
       """
       defmodule Heron.Test.Fixtures.RaisingStartWindow do
         use Heron.Migration, description: "Test migration whose start window raises"
         def query(_run), do: nil
         def migrate_batch(_records, _run), do: :ok
         def start_window, do: raise("start window exploded")
       end
       """},
      {"19700101000107_raising_owner.ex",
       """
       defmodule Heron.Test.Fixtures.RaisingOwner do
         use Heron.Migration, description: "Test migration whose owner raises"
         def query(_run), do: nil
         def migrate_batch(_records, _run), do: :ok
         def owner, do: raise("owner exploded")
       end
       """}
    ]

    modules =
      for {file, source} <- sources do
        [{module, _}] = Code.compile_string(source, file)
        module
      end

    on_exit(fn ->
      for module <- modules do
        :code.delete(module)
        :code.purge(module)
      end
    end)

    [description, start_window, owner] = modules
    %{raising_description: description, raising_start_window: start_window, raising_owner: owner}
  end

  test "a migration whose description raises is listed as broken, alongside the others",
       %{raising_description: module} do
    migrations = Heron.list_migrations()

    assert %{broken: "description exploded", description: nil} = Enum.find(migrations, &(&1.module == module))
    assert %{broken: nil} = Enum.find(migrations, &(&1.module == Noop))
  end

  test "a migration whose start window raises is listed as broken", %{raising_start_window: module} do
    assert %{broken: "start window exploded"} = Enum.find(Heron.list_migrations(), &(&1.module == module))
  end

  test "a migration whose owner raises is listed as broken", %{raising_owner: module} do
    assert %{broken: "owner exploded"} = Enum.find(Heron.list_migrations(), &(&1.module == module))
  end

  test "the dashboard renders both", %{raising_description: description, raising_start_window: start_window} do
    {:ok, view, _html} = live(build_conn(), "/open?status=failed")

    for module <- [description, start_window] do
      selector = "[data-qa='heron-migration-#{module.__migration_timestamp__()}'] [data-qa='heron-broken']"
      assert has_element?(view, selector)
    end
  end
end
