defmodule Heron.TablesKeyTypesTest do
  # Creates and drops its own database, with a repo whose migrations default to UUID keys.
  use ExUnit.Case, async: false

  alias Ecto.Adapters.Postgres

  defmodule UuidRepo do
    use Ecto.Repo, otp_app: :heron, adapter: Ecto.Adapters.Postgres
  end

  defmodule AddHeron do
    use Ecto.Migration

    def up, do: Heron.Tables.up()
    def down, do: Heron.Tables.down()
  end

  setup do
    config =
      :heron
      |> Application.fetch_env!(Heron.TestRepo)
      |> Keyword.drop([:pool, :priv])
      |> Keyword.merge(
        database: "heron_uuid_keys_test",
        migration_primary_key: [type: :binary_id],
        migration_foreign_key: [type: :binary_id]
      )

    Application.put_env(:heron, UuidRepo, config)
    Postgres.storage_down(config)
    :ok = Postgres.storage_up(config)
    start_supervised!(UuidRepo)

    on_exit(fn ->
      Postgres.storage_down(config)
      Application.delete_env(:heron, UuidRepo)
    end)
  end

  test "Heron's tables keep integer ids when the host defaults to UUID keys" do
    :ok = Ecto.Migrator.up(UuidRepo, 1, AddHeron, log: false)

    %{rows: rows} =
      UuidRepo.query!("""
      SELECT table_name, column_name, data_type FROM information_schema.columns
      WHERE (table_name, column_name) IN (('heron_runs', 'id'), ('heron_log_entries', 'id'), ('heron_log_entries', 'run_id'))
      ORDER BY table_name, column_name
      """)

    assert rows == [
             ["heron_log_entries", "id", "bigint"],
             ["heron_log_entries", "run_id", "bigint"],
             ["heron_runs", "id", "bigint"]
           ]
  end
end
