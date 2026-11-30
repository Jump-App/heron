defmodule Heron.DataCase do
  @moduledoc false

  use ExUnit.CaseTemplate

  alias Ecto.Adapters.SQL.Sandbox

  using do
    quote do
      use Oban.Testing, repo: Heron.TestRepo

      import Ecto.Query
      import Heron.DataCase

      alias Heron.TestRepo, as: Repo
    end
  end

  setup tags do
    pid = Sandbox.start_owner!(Heron.TestRepo, shared: not tags[:async])
    on_exit(fn -> Sandbox.stop_owner(pid) end)
    :ok
  end

  @doc "Inserts a `Heron.Run` or `Heron.LogEntry` with example values, overridden by `attrs`."
  def create(schema, attrs \\ [])

  def create(Heron.Run, attrs) do
    insert!(Heron.Run, %{migration_name: "Example", migration_timestamp: "20260303120000", status: :pending}, attrs)
  end

  def create(Heron.LogEntry, attrs) do
    insert!(Heron.LogEntry, %{level: :info, message: "Migration started"}, attrs)
  end

  defp insert!(schema, defaults, attrs) do
    schema
    |> struct!(Map.merge(defaults, Map.new(attrs)))
    |> Heron.TestRepo.insert!()
  end

  @doc "Changeset errors as a map of field to messages."
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end

  @doc "Temporarily sets Heron config keys for the current test."
  def put_heron_env(key, value) do
    previous = Application.fetch_env(:heron, key)
    Application.put_env(:heron, key, value)

    ExUnit.Callbacks.on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:heron, key, value)
        :error -> Application.delete_env(:heron, key)
      end
    end)
  end
end
