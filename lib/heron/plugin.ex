defmodule Heron.Plugin do
  @moduledoc """
  The Oban plugin that keeps Heron's runs moving.

      config :my_app, Oban,
        plugins: [Heron.Plugin, {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(30)}],
        queues: [heron: 1]

  Every `:interval` the leader node enqueues `Heron.Jobs.ResumeOrphanedRuns`, which resumes runs
  whose jobs were lost, for example when a node shut down. Unless `auto_start: false`, it also
  enqueues `Heron.Jobs.StartNext`, which starts the next eligible migration when no run is active.

  Instead of this plugin, you can schedule those two workers (or your own, see `Heron.Jobs`) with
  Oban's cron plugin.

  A job that was executing when its node died stays `executing` in Oban until a Lifeline plugin
  rescues it (`Oban.Plugins.Lifeline`, or Oban Pro's DynamicLifeline). Until then Heron treats the
  run as alive, so it is neither resumed nor replaced, and automatic starts wait. Run a Lifeline
  plugin alongside Heron; this plugin logs a warning at startup when it finds none.

  `rescue_after` doesn't need to exceed your longest batch: a job that is still working keeps its
  run fresh, so Heron doesn't resume the run even after Lifeline rescues the job, and a process
  Lifeline detached from its job still stops when the run is stopped or taken over. See "Ownership"
  in `Heron.Jobs.RunMigration`.

  The plugin refuses to start, which stops its Oban instance from starting, unless that instance is
  the one Heron is configured with (`:oban`) and uses Heron's `:repo`. Heron inserts its jobs in the
  same transaction as its runs, so a different repo would let a run and its job commit separately.

  Options:

    * `:auto_start` - start eligible migrations automatically (default: `true`).
    * `:interval` - milliseconds between ticks (default: five minutes).
  """

  @behaviour Oban.Plugin

  use GenServer

  alias Heron.Jobs
  alias Oban.Peer

  require Logger

  @default_interval to_timeout(minute: 5)

  @impl Oban.Plugin
  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :name)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @impl Oban.Plugin
  def validate(opts) do
    Oban.Validation.validate_schema(opts,
      conf: :any,
      name: :any,
      auto_start: :boolean,
      interval: :pos_integer
    )
  end

  @impl GenServer
  def init(opts) do
    conf = Keyword.fetch!(opts, :conf)

    if conf.name != Heron.Config.oban() do
      raise ArgumentError,
            "Heron.Plugin is in the Oban instance #{inspect(conf.name)}, but Heron is configured to use " <>
              "#{inspect(Heron.Config.oban())}. Set `config :heron, oban: #{inspect(conf.name)}`, or move the " <>
              "plugin to #{inspect(Heron.Config.oban())}."
    end

    if conf.repo != Heron.Config.repo() do
      raise ArgumentError,
            "Heron.Plugin's Oban instance #{inspect(conf.name)} uses #{inspect(conf.repo)}, but Heron is " <>
              "configured with #{inspect(Heron.Config.repo())}. Heron inserts jobs in the same transaction " <>
              "as its runs, so Oban must use Heron's repo."
    end

    if not lifeline?(conf) do
      Logger.warning(
        "Heron.Plugin found no Lifeline plugin in #{inspect(conf.name)}. Runs whose job was executing " <>
          "on a node that died will not be resumed until one rescues the job; add Oban.Plugins.Lifeline."
      )
    end

    state = %{
      conf: conf,
      auto_start: Keyword.get(opts, :auto_start, true),
      interval: Keyword.get(opts, :interval, @default_interval)
    }

    {:ok, schedule(state)}
  end

  @impl GenServer
  def handle_info(:tick, state) do
    if Peer.leader?(state.conf), do: enqueue(state)
    {:noreply, schedule(state)}
  end

  defp enqueue(state) do
    jobs = [Jobs.new(:resume_orphaned_runs, %{})]
    jobs = if state.auto_start, do: jobs ++ [Jobs.new(:start_next, %{})], else: jobs

    Enum.each(jobs, fn job ->
      case Oban.insert(state.conf.name, job) do
        {:ok, _job} ->
          :ok

        {:error, reason} ->
          Logger.warning("Heron.Plugin could not enqueue #{inspect(job.changes.worker)}: #{inspect(reason)}")
      end
    end)
  end

  defp lifeline?(conf) do
    Enum.any?(conf.plugins, fn
      {module, _opts} -> lifeline_module?(module)
      module -> lifeline_module?(module)
    end)
  end

  defp lifeline_module?(module) when is_atom(module),
    do: module |> Module.split() |> List.last() |> String.ends_with?("Lifeline")

  defp lifeline_module?(_other), do: false

  defp schedule(state) do
    Process.send_after(self(), :tick, state.interval)
    state
  end
end
