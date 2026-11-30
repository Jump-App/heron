defmodule Heron.Test.Notifier do
  @moduledoc false

  @behaviour Heron.Notifier

  @impl Heron.Notifier
  def handle_event(event, run) do
    case Application.get_env(:heron, :test_notifier) do
      {pid, behavior} ->
        send(pid, {:notified, event, run.id})
        misbehave(behavior)

      nil ->
        :ok
    end
  end

  defp misbehave(:raise), do: raise("deliberate notifier failure")
  defp misbehave(:throw), do: throw(:deliberate)
  defp misbehave(:ok), do: :ok
end
