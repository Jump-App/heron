defmodule Heron.Config do
  @schema NimbleOptions.new!(
            repo: [
              type: :atom,
              required: true,
              doc: "The `Ecto.Repo` that holds the migration tables and data. Heron's Oban instance must use it too."
            ],
            otp_app: [type: :atom, required: true, doc: "The application whose modules are scanned for migrations."],
            namespaces: [
              type: {:list, :atom},
              required: true,
              doc: "Module namespaces that hold migrations, e.g. `[MyApp.DataMigrations]`."
            ],
            oban: [type: :atom, default: Oban, doc: "The name of the Oban instance Heron enqueues jobs on."],
            queue: [type: :atom, default: :heron, doc: "The Oban queue Heron's jobs run on."],
            notifiers: [type: {:list, :atom}, default: [], doc: "Modules implementing `Heron.Notifier`."],
            run_log: [type: :atom, default: Heron.RunLog.Ecto, doc: "A module implementing `Heron.RunLog`."],
            pubsub: [type: :atom, default: nil, doc: "A `Phoenix.PubSub` server for live dashboard updates."],
            start_windows: [
              type: {:map, :atom, :atom},
              default: %{},
              doc: "Named start windows, mapping a name to a module implementing `Heron.StartWindow`."
            ],
            require_owner?: [
              type: :boolean,
              default: false,
              doc: "Whether every migration must set `:owner`. `Heron.Registry.list/0` raises if one doesn't."
            ],
            workers: [
              type: :keyword_list,
              default: [],
              keys: [
                run_migration: [type: :atom],
                finalize_run: [type: :atom],
                resume_orphaned_runs: [type: :atom],
                start_next: [type: :atom]
              ],
              doc: "Your own Oban worker modules for Heron's jobs. See `Heron.Jobs`."
            ],
            ui: [
              type: :keyword_list,
              default: [],
              keys: [
                show_owner?: [
                  type: :boolean,
                  default: false,
                  doc: "Whether the dashboard shows each migration's `:owner`."
                ]
              ],
              doc: "Settings that only affect the dashboard."
            ]
          )

  @moduledoc """
  Reads Heron's application configuration.

      config :heron,
        repo: MyApp.Repo,
        otp_app: :my_app,
        namespaces: [MyApp.DataMigrations]

  Options:

  #{NimbleOptions.docs(@schema)}
  """

  @doc "Validates the current configuration, raising on invalid or missing options."
  @spec validate!() :: keyword()
  def validate! do
    :heron
    |> Application.get_all_env()
    |> Keyword.take(Keyword.keys(@schema.schema))
    |> NimbleOptions.validate!(@schema)
  end

  @spec repo() :: module()
  def repo, do: fetch!(:repo)

  @spec otp_app() :: atom()
  def otp_app, do: fetch!(:otp_app)

  @spec namespaces() :: [module()]
  def namespaces, do: fetch!(:namespaces)

  @spec oban() :: atom()
  def oban, do: get(:oban, Oban)

  @spec queue() :: atom()
  def queue, do: get(:queue, :heron)

  @spec notifiers() :: [module()]
  def notifiers, do: get(:notifiers, [])

  @spec run_log() :: module()
  def run_log, do: get(:run_log, Heron.RunLog.Ecto)

  @spec pubsub() :: atom() | nil
  def pubsub, do: get(:pubsub, nil)

  @spec start_windows() :: %{atom() => module()}
  def start_windows, do: get(:start_windows, %{})

  @spec require_owner?() :: boolean()
  def require_owner?, do: get(:require_owner?, false)

  @spec show_owner?() :: boolean()
  def show_owner?, do: Keyword.get(ui(), :show_owner?, false)

  @spec workers() :: keyword(module())
  def workers, do: get(:workers, [])

  @spec ui() :: keyword()
  def ui, do: get(:ui, [])

  defp get(key, default), do: Application.get_env(:heron, key, default)

  defp fetch!(key) do
    case Application.fetch_env(:heron, key) do
      {:ok, value} -> value
      :error -> raise ArgumentError, "Heron requires `config :heron, #{key}: ...`"
    end
  end
end
