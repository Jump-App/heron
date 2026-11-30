defmodule Heron.PluginTest do
  # The plugin inserts from its own process, and its Oban instance runs outside the test process.
  use Heron.DataCase, async: false

  import ExUnit.CaptureLog

  alias Heron.Jobs.ResumeOrphanedRuns
  alias Heron.Jobs.StartNext

  defp tick(opts) do
    put_heron_env(:oban, Heron.PluginTestOban)

    oban =
      start_supervised!(
        {Oban,
         name: Heron.PluginTestOban,
         repo: Heron.TestRepo,
         queues: false,
         plugins: [],
         stage_interval: :infinity,
         peer: {Oban.Peers.Isolated, leader?: true}}
      )

    conf = Oban.config(Heron.PluginTestOban)
    pid = start_supervised!({Heron.Plugin, Keyword.merge([conf: conf, interval: 60_000], opts)})
    send(pid, :tick)
    :sys.get_state(pid)
    oban
  end

  test "enqueues the orphan sweep on every tick" do
    tick(auto_start: false)

    assert_enqueued(worker: ResumeOrphanedRuns)
    refute_enqueued(worker: StartNext)
  end

  test "also enqueues the starter by default" do
    tick([])

    assert_enqueued(worker: ResumeOrphanedRuns)
    assert_enqueued(worker: StartNext)
  end

  test "validates its options" do
    assert {:error, _} = Heron.Plugin.validate(auto_start: "yes")
    assert :ok = Heron.Plugin.validate(auto_start: true, interval: 1_000)
  end

  describe "Lifeline check" do
    defp start_with_plugins(plugins) do
      conf = %{Oban.config() | plugins: plugins}
      capture_log(fn -> start_supervised!({Heron.Plugin, conf: conf, interval: 60_000}) end)
    end

    test "warns when no Lifeline plugin is configured" do
      assert start_with_plugins([]) =~ "found no Lifeline plugin"
    end

    test "accepts Oban.Plugins.Lifeline" do
      refute start_with_plugins([{Oban.Plugins.Lifeline, []}]) =~ "Lifeline plugin"
    end

    test "accepts Oban.Lifeline, its name since Oban 2.24" do
      refute start_with_plugins([{Oban.Lifeline, []}]) =~ "Lifeline plugin"
    end
  end

  describe "configuration check" do
    defp start_error(conf) do
      {:error, {{%ArgumentError{message: message}, _stacktrace}, _child}} =
        start_supervised({Heron.Plugin, conf: conf, interval: 60_000})

      message
    end

    test "refuses to start when Oban uses a different repo than Heron" do
      conf = %{Oban.config() | plugins: [{Oban.Plugins.Lifeline, []}], repo: Heron.PluginTest.OtherRepo}

      assert start_error(conf) =~ "Oban must use Heron's repo"
    end

    test "refuses to start in an Oban instance Heron isn't configured to use" do
      conf = %{Oban.config() | plugins: [{Oban.Plugins.Lifeline, []}], name: Heron.PluginTest.OtherOban}

      assert start_error(conf) =~ "Heron is configured to use Oban"
    end

    test "starts in the configured Oban instance with Heron's repo" do
      conf = %{Oban.config() | plugins: [{Oban.Plugins.Lifeline, []}]}

      assert {:ok, _pid} = start_supervised({Heron.Plugin, conf: conf, interval: 60_000})
    end
  end
end
