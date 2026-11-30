defmodule Heron.Test.OffPeak do
  @moduledoc false

  @behaviour Heron.StartWindow

  @impl Heron.StartWindow
  def open?(now), do: now.hour < 9 or now.hour >= 18
end

defmodule Heron.Test.BrokenWindow do
  @moduledoc false

  @behaviour Heron.StartWindow

  @impl Heron.StartWindow
  def open?(_now), do: raise("broken window")
end
