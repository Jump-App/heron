defmodule Heron.StartTest do
  use Heron.DataCase, async: true

  alias Heron.Test.Fixtures.Noop

  test "starting an interrupted migration keeps the interrupted run's metadata" do
    {:ok, run} = Heron.begin_migration(Noop, metadata: %{"account_id" => "acct_1"})
    {:ok, _stopped} = Heron.stop_run(run)

    assert {:ok, started} = Heron.begin_migration(Noop)

    assert started.metadata == %{"account_id" => "acct_1"}
  end

  test "starting a migration fresh uses no metadata" do
    assert {:ok, %Heron.Run{metadata: metadata}} = Heron.begin_migration(Noop)
    assert metadata == %{}
  end

  test "refuses a migration outside the configured namespaces" do
    module = compile_outside!("Heron.Elsewhere.Outside", "19700101000097_outside.ex")

    assert Heron.begin_migration(module) == {:error, :not_registered}
    assert Heron.latest_run_for_timestamp("19700101000097") == nil
  end

  test "refuses a module that shares a registered migration's timestamp" do
    module = compile_outside!("Heron.Elsewhere.NoopTwin", "#{Noop.__migration_timestamp__()}_noop_twin.ex")

    assert Heron.begin_migration(module) == {:error, :not_registered}
    assert Heron.latest_run_for_timestamp(Noop.__migration_timestamp__()) == nil
  end

  defp compile_outside!(name, file) do
    source = """
    defmodule #{name} do
      use Heron.Migration, description: "x"
      def query(_run), do: nil
      def migrate_batch(_records, _run), do: :ok
    end
    """

    [{module, _}] = Code.compile_string(source, file)
    on_exit(fn -> :code.purge(module) && :code.delete(module) end)
    module
  end
end

defmodule Heron.StartRaceTest do
  # Commits for real: the race needs two transactions on separate connections.
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias Heron.Test.Fixtures.ReversibleChild
  alias Heron.Test.Fixtures.ReversibleParent
  alias Heron.TestRepo, as: Repo

  @timestamps [ReversibleParent.__migration_timestamp__(), ReversibleChild.__migration_timestamp__()]

  defp unboxed(fun), do: Sandbox.unboxed_run(Repo, fun)

  defp clean do
    unboxed(fn ->
      Repo.query!("DELETE FROM heron_runs WHERE migration_timestamp = ANY($1)", [@timestamps])
    end)
  end

  setup do
    clean()
    on_exit(&clean/0)

    unboxed(fn ->
      {:ok, _run} =
        Heron.create_run(%{
          migration_name: "ReversibleParent",
          migration_timestamp: ReversibleParent.__migration_timestamp__(),
          status: :completed
        })
    end)

    :ok
  end

  test "a child's start and its parent's revert can't both begin" do
    parent = self()

    tasks =
      for start <- [
            fn -> Heron.begin_migration(ReversibleChild) end,
            fn -> Heron.begin_migration(ReversibleParent, direction: :reverse) end
          ] do
        Task.async(fn ->
          unboxed(fn ->
            send(parent, {:ready, self()})

            receive do
              :go -> start.()
            end
          end)
        end)
      end

    for _ <- tasks, do: assert_receive({:ready, _pid}, 5_000)
    Enum.each(tasks, &send(&1.pid, :go))

    results = Enum.map(tasks, &Task.await(&1, 15_000))

    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
  end
end

defmodule Heron.StaleStartTest do
  # Commits for real: the other run has to commit while this start is between its read and insert.
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias Heron.Test.Fixtures.PausingStart
  alias Heron.TestRepo, as: Repo

  @timestamp PausingStart.__migration_timestamp__()

  defp unboxed(fun), do: Sandbox.unboxed_run(Repo, fun)

  defp clean do
    unboxed(fn -> Repo.query!("DELETE FROM heron_runs WHERE migration_timestamp = $1", [@timestamp]) end)
  end

  defp create_run!(status) do
    unboxed(fn ->
      {:ok, run} = Heron.create_run(%{migration_name: "PausingStart", migration_timestamp: @timestamp, status: status})
      run
    end)
  end

  setup do
    clean()
    on_exit(&clean/0)

    previous = Application.fetch_env(:heron, :pause_start)
    Application.put_env(:heron, :pause_start, self())

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:heron, :pause_start, value)
        :error -> Application.delete_env(:heron, :pause_start)
      end
    end)
  end

  test "a start refuses to go ahead when another run committed after it read the migration's runs" do
    create_run!(:failed)
    start = Task.async(fn -> unboxed(fn -> Heron.begin_migration(PausingStart) end) end)
    assert_receive {:paused, paused}, 5_000

    completed = create_run!(:completed)
    send(paused, :go)

    assert Task.await(start, 15_000) == {:error, :superseded}
    assert unboxed(fn -> Heron.latest_run_for_timestamp(@timestamp) end).id == completed.id
  end
end
