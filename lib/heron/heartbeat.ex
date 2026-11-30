defmodule Heron.Heartbeat do
  @moduledoc false

  # Keeps a run's `updated_at` fresh while the process working on it is alive, so recovery doesn't
  # treat the run as orphaned, and ends that process once the run is stopped or taken over. The
  # heartbeat monitors its owner rather than linking to it: a link doesn't end the heartbeat when its
  # owner exits normally. Each beat runs in a process of its own, so one that blocks can't keep the
  # heartbeat from stopping, noticing its owner's death, or giving up.

  require Logger

  @give_up_ms to_timeout(minute: 5)
  @beat_timeout_ms to_timeout(second: 15)
  @stop_timeout_ms to_timeout(second: 1)

  @type beat :: (-> :ok | :lost | :done)

  @doc """
  Calls `beat` every `interval_ms` until `stop/1` is called, the calling process exits, or `beat`
  returns `:done`. When `beat` returns `:lost`, the calling process is killed.

  A beat that raises, exits, throws or takes longer than `:beat_timeout_ms` (default 15 seconds) is
  retried on the next tick. If beats keep failing for `:give_up_ms` (default five minutes), the
  calling process is killed, since recovery may soon treat the run as orphaned.
  """
  @spec start(beat(), pos_integer(), keyword()) :: pid()
  def start(beat, interval_ms, opts \\ []) when is_function(beat, 0) and is_integer(interval_ms) and interval_ms > 0 do
    owner = self()
    callers = [owner | Process.get(:"$callers", [])]
    give_up_ms = Keyword.get(opts, :give_up_ms, @give_up_ms)
    beat_timeout_ms = Keyword.get(opts, :beat_timeout_ms, @beat_timeout_ms)

    spawn(fn ->
      Process.put(:"$callers", callers)

      state = %{
        owner: owner,
        ref: Process.monitor(owner),
        beat: beat,
        callers: [self() | callers],
        interval: interval_ms,
        beat_timeout: beat_timeout_ms,
        give_up: give_up_ms
      }

      loop(state, nil)
    end)
  end

  @doc "Stops the heartbeat, waiting up to a second for it to exit before killing it."
  @spec stop(pid()) :: :ok
  def stop(pid) do
    ref = Process.monitor(pid)
    send(pid, :stop)

    receive do
      {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
    after
      @stop_timeout_ms ->
        Process.exit(pid, :kill)

        receive do
          {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
        end
    end
  end

  defp loop(%{ref: ref} = state, failing_since) do
    receive do
      :stop -> :ok
      {:DOWN, ^ref, :process, _owner, _reason} -> :ok
    after
      state.interval -> state |> run_beat() |> handle(state, failing_since)
    end
  end

  defp run_beat(%{ref: owner_ref} = state) do
    heartbeat = self()
    result_ref = make_ref()

    {pid, beat_ref} =
      spawn_monitor(fn ->
        Process.put(:"$callers", state.callers)
        send(heartbeat, {result_ref, safe_beat(state.beat)})
      end)

    receive do
      {^result_ref, result} ->
        Process.demonitor(beat_ref, [:flush])
        result

      {:DOWN, ^beat_ref, :process, ^pid, reason} ->
        {:failed, "beat exited: #{inspect(reason)}"}

      # A beat in progress is left to finish its query rather than killed partway through it, which
      # would drop its database connection.
      :stop ->
        Process.demonitor(beat_ref, [:flush])
        :stopped

      {:DOWN, ^owner_ref, :process, _owner, _reason} ->
        Process.demonitor(beat_ref, [:flush])
        :stopped
    after
      state.beat_timeout ->
        Process.exit(pid, :kill)
        {:failed, "beat timed out after #{state.beat_timeout}ms"}
    end
  end

  defp safe_beat(beat) do
    beat.()
  rescue
    exception -> {:failed, Exception.message(exception)}
  catch
    kind, reason when kind in [:exit, :throw] -> {:failed, "#{kind}: #{inspect(reason)}"}
  end

  defp handle(:ok, state, _failing_since), do: loop(state, nil)
  defp handle(:done, _state, _failing_since), do: :ok
  defp handle(:stopped, _state, _failing_since), do: :ok

  defp handle(:lost, state, _failing_since) do
    Logger.warning("Heron stopped a process working on a run that was stopped or taken over")
    Process.exit(state.owner, :kill)
  end

  defp handle({:failed, message}, state, failing_since) do
    now = System.monotonic_time(:millisecond)
    failing_since = failing_since || now

    if now - failing_since >= state.give_up do
      Logger.error("Heron couldn't keep a run fresh for #{state.give_up}ms (#{message}); stopping its process")
      Process.exit(state.owner, :kill)
    else
      Logger.warning("Heron couldn't keep a run fresh, retrying: #{message}")
      loop(state, failing_since)
    end
  end
end
