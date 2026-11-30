defmodule Heron.RunLog do
  @moduledoc """
  Stores the progress and error messages recorded against a run.

  The default, `Heron.RunLog.Ecto`, writes them to the log entries table. Heron never deletes them;
  prune old entries yourself if they grow too large. To send them elsewhere, implement this
  behaviour and configure it:

      config :heron, run_log: MyApp.MigrationLog
  """

  alias Heron.Run

  @type level :: :info | :warning | :error
  @type entry :: %{level: level(), message: String.t(), inserted_at: DateTime.t()}

  @doc "Records `message` against `run`."
  @callback log(Run.t(), level(), String.t()) :: any()

  @doc "The newest `limit` entries for `run`, oldest first."
  @callback list(Run.t(), limit :: pos_integer()) :: [entry()]
end
