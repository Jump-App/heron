defmodule Heron.StartWindow do
  @moduledoc """
  Decides when a migration may be started automatically.

  Define a window, give it a name in config, and opt migrations into it:

      defmodule MyApp.OffPeak do
        @behaviour Heron.StartWindow

        @impl Heron.StartWindow
        def open?(now), do: now.hour < 6 or now.hour >= 22
      end

      config :heron, start_windows: %{off_peak: MyApp.OffPeak}

      use Heron.Migration, description: "...", start_window: :off_peak

  Windows only gate automatic starts by `Heron.Plugin`. A run that is already going keeps going
  when its window closes, and an operator can start a migration at any time.
  """

  require Logger

  @callback open?(now :: DateTime.t()) :: boolean()

  @doc """
  Whether the window named `name` is open at `now`. `nil` is always open. A name missing from the
  `:start_windows` config is treated as closed, so a typo never starts a migration at the wrong time.
  """
  @spec open?(atom() | nil, DateTime.t()) :: boolean()
  def open?(nil, _now), do: true

  def open?(name, now) when is_atom(name) do
    case Map.fetch(Heron.Config.start_windows(), name) do
      {:ok, module} ->
        module.open?(now)

      :error ->
        Logger.warning("Heron start window #{inspect(name)} is not configured; treating it as closed")
        false
    end
  end
end
