defmodule Heron.ReadBudget do
  @moduledoc false

  # The client waits a little longer than the server's statement_timeout, so Postgres is the one to
  # cancel a statement and the connection survives.
  @client_margin_ms 500
  @grace_ms 1_000

  @doc """
  Runs `fun`'s reads in a task within one time budget.

  `fun` receives a `step` function. `step.(statement)` calls `statement.(opts)` with whatever budget
  is left, applied as both the server's `statement_timeout` and the client timeout in `opts`.

  Returns `{:ok, result}`, or `{:error, reason}`: `:budget_exhausted`, the exception `fun` raised,
  `{:exit, reason}` or `{:throw, value}`. The work runs in a process that isn't linked to the caller,
  so nothing `fun` does can take the caller down. That process uses its own connection, so it doesn't
  see writes the caller hasn't committed.
  """
  @spec run(module(), pos_integer(), (((keyword() -> term()) -> term()) -> term())) ::
          {:ok, term()} | {:error, term()}
  def run(repo, budget_ms, fun) when is_integer(budget_ms) and budget_ms > 0 and is_function(fun, 1) do
    deadline = System.monotonic_time(:millisecond) + budget_ms
    wait_ms = budget_ms + @grace_ms

    run_unlinked(fn -> run_within(repo, deadline, wait_ms, fun) end, wait_ms)
  end

  # The result travels in the exit reason, so it arrives with the :DOWN message. `$callers` lets the
  # process use a test sandbox connection allowed for the caller.
  defp run_unlinked(work, wait_ms) do
    caller = self()
    callers = [caller | Process.get(:"$callers", [])]

    {pid, ref} =
      spawn_monitor(fn ->
        Process.put(:"$callers", callers)
        exit({:shutdown, {__MODULE__, work.()}})
      end)

    watch(pid, caller, wait_ms)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:shutdown, {__MODULE__, result}}} -> result
      {:DOWN, ^ref, :process, ^pid, reason} -> {:error, {:exit, reason}}
    after
      wait_ms ->
        Process.exit(pid, :kill)

        receive do
          {:DOWN, ^ref, :process, ^pid, _reason} -> {:error, :budget_exhausted}
        end
    end
  end

  # The caller enforces the deadline only while it's waiting. This watcher also ends the work when
  # the caller exits, or at the deadline if the caller can't act on it.
  defp watch(worker, caller, wait_ms) do
    spawn(fn ->
      worker_ref = Process.monitor(worker)
      caller_ref = Process.monitor(caller)

      receive do
        {:DOWN, ^worker_ref, :process, _pid, _reason} -> :ok
        {:DOWN, ^caller_ref, :process, _pid, _reason} -> Process.exit(worker, :kill)
      after
        wait_ms -> Process.exit(worker, :kill)
      end
    end)
  end

  defp run_within(repo, deadline, wait_ms, fun) do
    repo.transaction(
      fn ->
        %{rows: [[previous_timeout]]} = repo.query!("SELECT current_setting('statement_timeout')")

        step = fn statement ->
          remaining_ms = deadline - System.monotonic_time(:millisecond)

          if remaining_ms <= 0, do: repo.rollback(:budget_exhausted)

          set_local_statement_timeout(repo, "#{remaining_ms}ms")
          statement.(timeout: remaining_ms + @client_margin_ms)
        end

        result = fun.(step)
        # Under a test sandbox this is a savepoint in the test's transaction, where the shortened
        # timeout would otherwise outlive it.
        set_local_statement_timeout(repo, previous_timeout)
        result
      end,
      timeout: wait_ms + @client_margin_ms
    )
  rescue
    error -> {:error, error}
  catch
    :exit, reason -> {:error, {:exit, reason}}
    :throw, value -> {:error, {:throw, value}}
  end

  defp set_local_statement_timeout(repo, value) do
    repo.query!("SELECT set_config('statement_timeout', $1, true)", [value])
  end
end
