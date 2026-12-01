defmodule Heron.Registry do
  @moduledoc """
  Discovers migration modules at runtime.

  A migration is a module directly under one of the configured `:namespaces` (for example
  `MyApp.DataMigrations.BackfillFoo` for `namespaces: [MyApp.DataMigrations]`) that uses
  `Heron.Migration`. Only modules compiled into the running node are found, so a node that does not
  have a new migration's code yet simply does not see it.
  """

  alias Heron.Config
  alias Heron.DuplicateTimestampError
  alias Heron.MissingOwnerError
  alias Heron.Util

  @doc "Every registered migration with its timestamp, oldest first."
  @spec list() :: [{module(), String.t()}]
  def list do
    namespaces = Enum.map(Config.namespaces(), &Module.split/1)

    all_modules()
    |> Enum.filter(&migration_module?(&1, namespaces))
    |> Enum.map(fn mod -> {mod, mod.__migration_timestamp__()} end)
    |> Enum.sort_by(fn {_module, timestamp} -> timestamp end)
    |> ensure_no_duplicate_timestamps!()
    |> ensure_owners!(Config.require_owner?())
  end

  @doc "Whether `module` is a registered migration."
  @spec migration?(term()) :: boolean()
  def migration?(module) when is_atom(module) do
    migration_module?(module, Enum.map(Config.namespaces(), &Module.split/1))
  end

  def migration?(_other), do: false

  @doc "The registered migration with `timestamp`, or `nil`."
  @spec get_by_timestamp(String.t()) :: {module(), String.t()} | nil
  def get_by_timestamp(timestamp) do
    Enum.find(list(), fn {_module, ts} -> ts == timestamp end)
  end

  @doc false
  @spec ensure_no_duplicate_timestamps!([{module(), String.t()}]) :: [{module(), String.t()}]
  def ensure_no_duplicate_timestamps!(entries) do
    entries
    |> Enum.group_by(fn {_mod, ts} -> ts end)
    |> Enum.find(fn {_ts, group} -> length(group) > 1 end)
    |> case do
      nil ->
        entries

      {timestamp, group} ->
        raise DuplicateTimestampError, timestamp: timestamp, modules: Enum.map(group, fn {mod, _} -> mod end)
    end
  end

  @doc false
  @spec ensure_owners!([{module(), String.t()}], boolean()) :: [{module(), String.t()}]
  def ensure_owners!(entries, false), do: entries

  def ensure_owners!(entries, true) do
    case for({module, _ts} <- entries, owner_missing?(module), do: module) do
      [] -> entries
      modules -> raise MissingOwnerError, modules: modules
    end
  end

  # An owner/0 that raises isn't reported here: the listing marks that migration broken instead.
  defp owner_missing?(module) do
    not Util.exported?(module, :owner, 0) or is_nil(module.owner())
  rescue
    _exception -> false
  catch
    _kind, _reason -> false
  end

  defp all_modules do
    app_modules =
      case :application.get_key(Config.otp_app(), :modules) do
        {:ok, mods} -> mods
        :undefined -> []
      end

    loaded = for {mod, _} <- :code.all_loaded(), elixir_module?(mod), do: mod

    Enum.uniq(app_modules ++ loaded)
  end

  defp elixir_module?(mod) when is_atom(mod), do: mod |> Atom.to_string() |> String.starts_with?("Elixir.")

  defp migration_module?(module, namespaces) do
    elixir_module?(module) and
      Enum.any?(namespaces, &direct_child?(Module.split(module), &1)) and
      Util.exported?(module, :__migration_timestamp__, 0)
  end

  defp direct_child?(parts, namespace),
    do: length(parts) == length(namespace) + 1 and List.starts_with?(parts, namespace)
end
