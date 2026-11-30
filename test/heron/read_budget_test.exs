defmodule Heron.ReadBudgetTest do
  use Heron.DataCase, async: true

  alias Heron.ReadBudget

  defp run(fun), do: ReadBudget.run(Repo, 5_000, fn step -> step.(fn _opts -> fun.() end) end)

  test "returns the result of the reads" do
    assert {:ok, %{rows: [[1]]}} = run(fn -> Repo.query!("SELECT 1") end)
  end

  test "runs the work in a process that isn't linked to the caller" do
    caller = self()

    assert {:ok, {worker, links}} = run(fn -> {self(), Process.info(self(), :links)} end)

    assert worker != caller
    refute caller in elem(links, 1)
  end

  test "returns an exception the work raised" do
    assert {:error, %RuntimeError{message: "boom"}} = run(fn -> raise "boom" end)
  end

  test "returns a value the work threw, leaving the caller running" do
    assert {:error, {:throw, :boom}} = run(fn -> throw(:boom) end)
  end

  test "returns an exit from the work" do
    assert {:error, {:exit, :boom}} = run(fn -> exit(:boom) end)
  end

  test "stops the work when the caller exits" do
    worker = start_stuck_work(5_000)
    ref = Process.monitor(worker.pid)

    Process.exit(worker.caller, :kill)

    assert_receive {:DOWN, ^ref, :process, _pid, :killed}, 1_000
  end

  test "stops the work at the deadline when the caller can't" do
    worker = start_stuck_work(50)
    ref = Process.monitor(worker.pid)

    :erlang.suspend_process(worker.caller)
    on_exit(fn -> Process.exit(worker.caller, :kill) end)

    assert_receive {:DOWN, ^ref, :process, _pid, :killed}, 3_000
  end

  test "returns by its deadline when the caller holds a connection" do
    started = System.monotonic_time(:millisecond)

    result =
      Repo.checkout(fn ->
        ReadBudget.run(Repo, 10, fn _step -> Process.sleep(:infinity) end)
      end)

    assert {:error, _reason} = result
    assert System.monotonic_time(:millisecond) - started < 2_000
  end

  # The work blocks outside the database, as a query builder or custom count could.
  defp start_stuck_work(budget_ms) do
    test = self()

    {:ok, caller} =
      Task.start(fn ->
        ReadBudget.run(Repo, budget_ms, fn _step ->
          send(test, {:working, self()})
          Process.sleep(:infinity)
        end)
      end)

    assert_receive {:working, pid}, 1_000
    %{caller: caller, pid: pid}
  end

  test "a dry run whose query throws throws to its caller instead of killing it" do
    assert catch_throw(Heron.dry_run(Heron.Test.Fixtures.QueryThrows, budget_ms: 5_000)) == :query_threw
  end
end
