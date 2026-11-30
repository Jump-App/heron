defmodule Heron.HeartbeatTest do
  use ExUnit.Case, async: true

  @moduletag :capture_log

  alias Heron.Heartbeat

  defp start_from_owner(test) do
    parent = self()

    owner =
      spawn(fn ->
        send(parent, {:heartbeat, Heartbeat.start(fn -> beat(test) end, 10)})

        receive do
          :exit_normally -> :ok
        end
      end)

    receive do
      {:heartbeat, heartbeat} -> {owner, heartbeat}
    end
  end

  defp beat(test) do
    send(test, :touched)
    :ok
  end

  defp owner do
    pid =
      spawn(fn ->
        receive do
          {:start, fun} -> fun.()
        end

        Process.sleep(:infinity)
      end)

    on_exit(fn -> Process.exit(pid, :kill) end)
    pid
  end

  defp start_in(owner, beat, opts \\ []) do
    test = self()
    send(owner, {:start, fn -> send(test, {:heartbeat, Heartbeat.start(beat, 10, opts)}) end})
    assert_receive {:heartbeat, heartbeat}, 1_000
    heartbeat
  end

  test "touches on every interval" do
    test = self()
    heartbeat = Heartbeat.start(fn -> beat(test) end, 10)

    assert_receive :touched
    assert_receive :touched
    Heartbeat.stop(heartbeat)
  end

  test "stops when its owner exits normally" do
    {owner, heartbeat} = start_from_owner(self())
    ref = Process.monitor(heartbeat)

    send(owner, :exit_normally)

    assert_receive {:DOWN, ^ref, :process, ^heartbeat, _reason}
  end

  test "stops when its owner is killed" do
    {owner, heartbeat} = start_from_owner(self())
    ref = Process.monitor(heartbeat)

    Process.exit(owner, :kill)

    assert_receive {:DOWN, ^ref, :process, ^heartbeat, _reason}
  end

  test "stops when asked" do
    heartbeat = Heartbeat.start(fn -> :ok end, 10)
    ref = Process.monitor(heartbeat)

    assert Heartbeat.stop(heartbeat) == :ok
    assert_receive {:DOWN, ^ref, :process, ^heartbeat, _reason}
  end

  test "kills its owner when the run is lost" do
    owner = owner()
    ref = Process.monitor(owner)

    start_in(owner, fn -> :lost end)

    assert_receive {:DOWN, ^ref, :process, ^owner, :killed}
  end

  test "ends without touching its owner when the run is done" do
    owner = owner()
    heartbeat = start_in(owner, fn -> :done end)
    ref = Process.monitor(heartbeat)

    assert_receive {:DOWN, ^ref, :process, ^heartbeat, _reason}
    assert Process.alive?(owner)
  end

  test "retries a beat that raises" do
    test = self()
    owner = owner()

    heartbeat =
      start_in(owner, fn ->
        send(test, :beat)
        raise "database unavailable"
      end)

    assert_receive :beat
    assert_receive :beat
    assert Process.alive?(heartbeat)
    assert Process.alive?(owner)
  end

  test "kills its owner once beats have failed for too long" do
    owner = owner()
    ref = Process.monitor(owner)

    start_in(owner, fn -> raise "database unavailable" end, give_up_ms: 50)

    assert_receive {:DOWN, ^ref, :process, ^owner, :killed}, 1_000
  end

  describe "a beat that blocks" do
    defp blocking_beat, do: fn -> Process.sleep(:infinity) end

    test "is given up on, and its owner killed, once beats have failed for long enough" do
      owner = owner()
      ref = Process.monitor(owner)

      start_in(owner, blocking_beat(), beat_timeout_ms: 20, give_up_ms: 50)

      assert_receive {:DOWN, ^ref, :process, ^owner, :killed}, 1_000
    end

    test "doesn't hold up stopping the heartbeat" do
      heartbeat = start_in(owner(), blocking_beat(), beat_timeout_ms: 60_000)
      Process.sleep(30)

      {elapsed_us, :ok} = :timer.tc(fn -> Heartbeat.stop(heartbeat) end)

      assert elapsed_us < 500_000
      refute Process.alive?(heartbeat)
    end

    test "doesn't keep the heartbeat alive after its owner dies" do
      owner = owner()
      heartbeat = start_in(owner, blocking_beat(), beat_timeout_ms: 60_000)
      ref = Process.monitor(heartbeat)
      Process.sleep(30)

      Process.exit(owner, :kill)

      assert_receive {:DOWN, ^ref, :process, ^heartbeat, _reason}, 500
    end
  end
end
