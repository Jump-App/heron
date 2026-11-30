defmodule Heron.Events do
  @moduledoc """
  Delivers run lifecycle events to the configured notifiers and, when `:pubsub` is configured, to
  `Phoenix.PubSub` subscribers. A failing notifier or broadcast is logged, never raised, so it can't
  affect the run.

  PubSub messages are `{event, run_id, payload}` tuples, where `event` is one of
  `:migration_pending`, `:migration_started`, `:migration_batch`, `:migration_completed`,
  `:migration_failed` or `:migration_stopped`.
  """

  alias Heron.Config
  alias Heron.Run

  require Logger

  @compile {:no_warn_undefined, Phoenix.PubSub}

  @spec topic(String.t()) :: String.t()
  def topic(run_id), do: "heron:run:#{run_id}"

  @spec all_topic() :: String.t()
  def all_topic, do: "heron:runs"

  @doc "Subscribes the caller to one run's events. A no-op without `:pubsub`."
  @spec subscribe(String.t()) :: :ok | {:error, term()}
  def subscribe(run_id), do: with_pubsub(&Phoenix.PubSub.subscribe(&1, topic(run_id)))

  @doc "Subscribes the caller to every run's events. A no-op without `:pubsub`."
  @spec subscribe_all() :: :ok | {:error, term()}
  def subscribe_all, do: with_pubsub(&Phoenix.PubSub.subscribe(&1, all_topic()))

  @spec unsubscribe(String.t()) :: :ok
  def unsubscribe(run_id), do: with_pubsub(&Phoenix.PubSub.unsubscribe(&1, topic(run_id)))

  @doc false
  @spec pending(Run.t()) :: :ok
  def pending(%Run{} = run), do: emit(:pending, run, %{status: run.status})

  @doc false
  @spec started(Run.t()) :: :ok
  def started(%Run{} = run), do: emit(:started, run, %{status: :running, started_at: run.started_at})

  @doc false
  @spec batch(Run.t()) :: :ok
  def batch(%Run{} = run) do
    emit(:batch, run, %{batches_processed: run.batches_processed, records_processed: run.records_processed})
  end

  @doc false
  @spec completed(Run.t()) :: :ok
  def completed(%Run{} = run) do
    emit(:completed, run, %{
      status: :completed,
      records_processed: run.records_processed,
      completed_at: run.completed_at
    })
  end

  @doc false
  @spec failed(Run.t(), String.t()) :: :ok
  def failed(%Run{} = run, error_message) do
    emit(:failed, %{run | error_message: run.error_message || error_message}, %{
      status: :failed,
      error_message: error_message
    })
  end

  @doc false
  @spec stopped(Run.t()) :: :ok
  def stopped(%Run{} = run), do: emit(:stopped, run, %{status: :stopped})

  defp emit(event, run, payload) do
    Enum.each(Config.notifiers(), &notify(&1, event, run))

    message = {:"migration_#{event}", run.id, payload}

    with_pubsub(&broadcast(&1, run.id, message))

    :ok
  end

  defp broadcast(pubsub, run_id, message) do
    Phoenix.PubSub.broadcast(pubsub, topic(run_id), message)
    Phoenix.PubSub.broadcast(pubsub, all_topic(), message)
  rescue
    error -> Logger.warning("Heron could not broadcast #{elem(message, 0)}: #{Exception.message(error)}")
  catch
    kind, reason when kind in [:exit, :throw] ->
      Logger.warning("Heron could not broadcast #{elem(message, 0)}: #{kind}: #{inspect(reason)}")
  end

  defp notify(notifier, event, run) do
    notifier.handle_event(event, run)
  rescue
    error -> log_failure(notifier, event, Exception.message(error))
  catch
    kind, reason when kind in [:exit, :throw] -> log_failure(notifier, event, "#{kind}: #{inspect(reason)}")
  end

  defp log_failure(notifier, event, detail) do
    Logger.warning("Heron notifier #{inspect(notifier)} failed on #{event}: #{detail}")
  end

  defp with_pubsub(fun) do
    case Config.pubsub() do
      nil -> :ok
      pubsub -> fun.(pubsub)
    end
  end
end
