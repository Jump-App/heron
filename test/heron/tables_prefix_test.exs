defmodule Heron.TablesPrefixTest do
  # Creates and drops its own database, so it can install Heron's tables outside `public`.
  use ExUnit.Case, async: false

  alias Ecto.Adapters.Postgres

  defmodule PrefixRepo do
    use Ecto.Repo, otp_app: :heron, adapter: Ecto.Adapters.Postgres
  end

  defmodule AddHeron do
    use Ecto.Migration

    def up, do: Heron.Tables.up()
    def down, do: Heron.Tables.down()
  end

  defmodule AddHeronWithPrefix do
    use Ecto.Migration

    def up, do: Heron.Tables.up(prefix: "Heron-Alt")
    def down, do: Heron.Tables.down(prefix: "Heron-Alt")
  end

  setup do
    config =
      :heron
      |> Application.fetch_env!(Heron.TestRepo)
      |> Keyword.drop([:pool, :priv])
      |> Keyword.put(:database, "heron_prefix_test")

    Application.put_env(:heron, PrefixRepo, config)
    Postgres.storage_down(config)
    :ok = Postgres.storage_up(config)
    start_supervised!(PrefixRepo)
    PrefixRepo.query!(~s(CREATE SCHEMA "Heron-Alt"))

    on_exit(fn ->
      Postgres.storage_down(config)
      Application.delete_env(:heron, PrefixRepo)
    end)
  end

  test "installs everything in the migration's prefix" do
    :ok = Ecto.Migrator.up(PrefixRepo, 1, AddHeron, log: false, prefix: "Heron-Alt")

    assert_installed_in("Heron-Alt")
  end

  test "installs everything in the :prefix option's schema" do
    :ok = Ecto.Migrator.up(PrefixRepo, 1, AddHeronWithPrefix, log: false)

    assert_installed_in("Heron-Alt")
  end

  test "rolls back everything it installed in that schema" do
    :ok = Ecto.Migrator.up(PrefixRepo, 1, AddHeron, log: false, prefix: "Heron-Alt")
    :ok = Ecto.Migrator.down(PrefixRepo, 1, AddHeron, log: false, prefix: "Heron-Alt")

    assert objects_in("Heron-Alt") == %{tables: [], types: []}
  end

  defp assert_installed_in(schema) do
    assert objects_in(schema) == %{
             tables: ["heron_log_entries", "heron_runs"],
             types: ["heron_log_level", "heron_run_direction", "heron_run_status"]
           }

    assert objects_in("public") == %{tables: [], types: []}

    %{rows: [[version]]} =
      PrefixRepo.query!("SELECT obj_description(to_regclass($1), 'pg_class')", [~s("#{schema}".heron_runs)])

    assert version == Integer.to_string(Heron.Tables.current_version())

    %{rows: [[referenced]]} =
      PrefixRepo.query!(
        "SELECT confrelid::regclass::text FROM pg_constraint WHERE conname = 'heron_log_entries_run_id_fkey'"
      )

    assert referenced == ~s("#{schema}".heron_runs)
  end

  defp objects_in(schema) do
    %{rows: tables} =
      PrefixRepo.query!("SELECT tablename FROM pg_tables WHERE schemaname = $1 AND tablename LIKE 'heron\\_%'", [schema])

    %{rows: types} =
      PrefixRepo.query!(
        """
        SELECT t.typname FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
        WHERE n.nspname = $1 AND t.typtype = 'e' AND t.typname LIKE 'heron\\_%'
        """,
        [schema]
      )

    %{tables: tables |> List.flatten() |> Enum.sort(), types: types |> List.flatten() |> Enum.sort()}
  end
end
