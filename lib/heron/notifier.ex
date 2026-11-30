defmodule Heron.Notifier do
  @moduledoc ~S"""
  Receives a migration run's lifecycle events, e.g. to send chat messages or update another system.

      config :heron, notifiers: [MyApp.MigrationNotifier]

      defmodule MyApp.MigrationNotifier do
        @behaviour Heron.Notifier

        @impl Heron.Notifier
        def handle_event(:failed, run), do: MyApp.Chat.post("#{run.migration_name} failed: #{run.error["kind"]}")
        def handle_event(_event, _run), do: :ok
      end

  Events:

    * `:pending` - a run was created.
    * `:started` - a run began processing batches. Sent once per run.
    * `:batch` - a batch finished. `run.records_processed` holds the progress.
    * `:completed` - the run finished, or was skipped.
    * `:failed` - the run failed. `run.error_message` holds the full message, which may contain
      record data; `run.error` holds a data-free classification (`Heron.ErrorShape`).
    * `:stopped` - an operator stopped the run.

  Notifiers run in the process that emitted the event, which may be an Oban job running a batch, so
  keep them fast: enqueue a job for slow work. A notifier that raises, exits or throws is logged and
  ignored; it can never fail a run. Use `Heron.migration_for/1` to find the run's migration module,
  and `run.origin` for where the run was started from, as passed to `Heron.start/2`,
  `Heron.revert/2` or `Heron.resume/2`.
  """

  alias Heron.Run

  @type event :: :pending | :started | :batch | :completed | :failed | :stopped

  @callback handle_event(event(), Run.t()) :: any()
end
