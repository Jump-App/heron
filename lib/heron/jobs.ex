defmodule Heron.Jobs do
  @moduledoc """
  Builds the Oban jobs Heron enqueues.

  By default Heron uses its own workers in `Heron.Jobs.*`. To run them through your own worker
  modules, for example to add your app's Oban hooks, alerting or naming, configure `:workers`:

      config :heron,
        workers: [
          run_migration: MyApp.DataMigrations.RunMigration,
          finalize_run: MyApp.DataMigrations.FinalizeRun,
          resume_orphaned_runs: MyApp.DataMigrations.ResumeOrphanedRuns,
          start_next: MyApp.DataMigrations.StartNext
        ]

  Each module is an Oban worker whose `perform/1` (or Oban Pro's `process/1`) passes the job to the
  matching Heron worker:

      defmodule MyApp.DataMigrations.RunMigration do
        use Oban.Worker, queue: :heron

        @impl Oban.Worker
        def perform(job), do: Heron.Jobs.RunMigration.perform(job)
      end

  Heron sets the queue, `max_attempts` and uniqueness of every job it inserts, so the options your
  worker declares don't affect Heron's jobs. Job args use string keys.
  """

  alias Heron.Config

  @type key :: :run_migration | :finalize_run | :resume_orphaned_runs | :start_next

  @defaults [
    run_migration: Heron.Jobs.RunMigration,
    finalize_run: Heron.Jobs.FinalizeRun,
    resume_orphaned_runs: Heron.Jobs.ResumeOrphanedRuns,
    start_next: Heron.Jobs.StartNext
  ]

  @run_unique [period: :infinity, fields: [:worker, :args], keys: [:run_id], states: :incomplete]
  @singleton_unique [period: :infinity, fields: [:worker], states: :incomplete]

  @doc "The worker module configured for `key`."
  @spec worker(key()) :: module()
  def worker(key), do: Keyword.get(Config.workers(), key, Keyword.fetch!(@defaults, key))

  @doc "The worker's name as Oban stores it in `oban_jobs.worker`."
  @spec worker_name(key()) :: String.t()
  def worker_name(key), do: key |> worker() |> inspect()

  @doc false
  @spec new(key(), map(), keyword()) :: Ecto.Changeset.t()
  def new(key, args, opts \\ []) do
    worker(key).new(args, Keyword.merge(default_opts(key), opts))
  end

  defp default_opts(key) do
    [queue: Config.queue(), max_attempts: 1]
    |> put_unique(key)
  end

  defp put_unique(opts, :finalize_run), do: Keyword.put(opts, :unique, @run_unique)
  defp put_unique(opts, :start_next), do: Keyword.put(opts, :unique, @singleton_unique)
  # Each batch enqueues the next while it is still executing, so a worker's own uniqueness would drop it.
  defp put_unique(opts, :run_migration), do: Keyword.put(opts, :unique, false)
  defp put_unique(opts, _key), do: opts

  @doc false
  def run_unique, do: @run_unique
end
