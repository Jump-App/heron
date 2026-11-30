defmodule Heron.Tables do
  @moduledoc """
  Creates and upgrades the tables Heron stores runs and log entries in.

  Call it from one of your own Ecto migrations:

      defmodule MyApp.Repo.Migrations.AddHeron do
        use Ecto.Migration

        def up, do: Heron.Tables.up(version: 1)
        def down, do: Heron.Tables.down(version: 1)
      end

  When a Heron release adds a version, generate a new migration that calls `up/1` with that version.
  Each version only runs once; the current version is stored as a comment on `heron_runs`.

  Heron creates the tables `heron_runs` and `heron_log_entries`, and the enum types
  `heron_run_status`, `heron_run_direction` and `heron_log_level`, all in one schema: `:prefix`, or
  the migration's prefix when run with one (`mix ecto.migrate --prefix`), or `"public"`. Heron's
  queries don't name a schema, so that schema must be on your repo's `search_path`.
  """

  use Ecto.Migration

  @current_version 1

  @doc "The newest table version this release of Heron knows about."
  @spec current_version() :: pos_integer()
  def current_version, do: @current_version

  @doc """
  Migrates up to `:version` (default: the newest), skipping versions already applied.

  Options: `:version` and `:prefix` (see the module docs).
  """
  @spec up(keyword()) :: :ok
  def up(opts \\ []) do
    prefix = schema_name(opts)
    target = Keyword.get(opts, :version, @current_version)
    initial = migrated_version(prefix: prefix)

    if initial < target do
      for version <- (initial + 1)..target, do: change(version, :up, prefix)
      record_version(prefix, target)
    end

    :ok
  end

  @doc """
  Migrates down to just below `:version` (default: 1, which drops everything).

  Options: `:version` and `:prefix` (see the module docs).
  """
  @spec down(keyword()) :: :ok
  def down(opts \\ []) do
    prefix = schema_name(opts)
    target = Keyword.get(opts, :version, 1)
    initial = migrated_version(prefix: prefix)

    if initial >= target do
      for version <- initial..target//-1, do: change(version, :down, prefix)
      if target > 1, do: record_version(prefix, target - 1)
    end

    :ok
  end

  @doc """
  The table version applied in Heron's schema (see the module docs), or `0` when the tables don't
  exist there.
  """
  @spec migrated_version(keyword()) :: non_neg_integer()
  def migrated_version(opts \\ []) do
    table = schema(schema_name(opts)) <> ".heron_runs"

    case repo().query!("SELECT obj_description(to_regclass($1), 'pg_class')", [table], log: false) do
      %{rows: [[version]]} when is_binary(version) -> String.to_integer(version)
      _ -> 0
    end
  end

  defp record_version(prefix, version) do
    execute("COMMENT ON TABLE #{schema(prefix)}.heron_runs IS '#{version}'")
  end

  defp change(1, :up, prefix) do
    execute(
      "CREATE TYPE #{schema(prefix)}.heron_run_status AS ENUM " <>
        "('pending', 'running', 'completed', 'failed', 'stopped', 'preview_failed')"
    )

    execute("CREATE TYPE #{schema(prefix)}.heron_run_direction AS ENUM ('forward', 'reverse')")
    execute("CREATE TYPE #{schema(prefix)}.heron_log_level AS ENUM ('info', 'warning', 'error')")

    create table(:heron_runs, primary_key: false, prefix: prefix) do
      add :id, :bigserial, primary_key: true
      add :migration_timestamp, :text, null: false
      add :migration_name, :text, null: false
      add :direction, enum_type(prefix, :heron_run_direction), null: false, default: "forward"
      add :status, enum_type(prefix, :heron_run_status), null: false, default: "pending"
      add :cursor, :text
      add :batches_processed, :bigint, null: false, default: 0
      add :records_processed, :bigint, null: false, default: 0
      add :records_baseline, :bigint, null: false, default: 0
      add :total_count, :bigint
      add :metadata, :map, null: false, default: %{}
      add :origin, :map, null: false, default: %{}
      add :error, :map
      add :error_message, :text
      add :oban_job_id, :bigint
      add :oban_job_attempt, :integer
      add :dependency_timestamps, {:array, :text}, null: false, default: []
      add :started_at, :utc_datetime_usec
      add :finalized_at, :utc_datetime_usec
      add :before_run_completed_at, :utc_datetime_usec
      add :completed_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create index(:heron_runs, [:migration_timestamp], prefix: prefix)
    create index(:heron_runs, [:status], prefix: prefix)

    create unique_index(:heron_runs, [:migration_timestamp],
             where: "status IN ('pending', 'running')",
             name: :heron_runs_one_active_per_timestamp,
             prefix: prefix
           )

    create table(:heron_log_entries, primary_key: false, prefix: prefix) do
      add :id, :bigserial, primary_key: true
      add :run_id, references(:heron_runs, type: :bigint, on_delete: :delete_all, prefix: prefix), null: false
      add :level, enum_type(prefix, :heron_log_level), null: false
      add :message, :text, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:heron_log_entries, [:run_id], prefix: prefix)
  end

  defp change(1, :down, prefix) do
    drop_if_exists table(:heron_log_entries, prefix: prefix)
    drop_if_exists table(:heron_runs, prefix: prefix)
    execute("DROP TYPE IF EXISTS #{schema(prefix)}.heron_log_level")
    execute("DROP TYPE IF EXISTS #{schema(prefix)}.heron_run_direction")
    execute("DROP TYPE IF EXISTS #{schema(prefix)}.heron_run_status")
  end

  # Ecto renders an atom column type as written, so this names the enum in the chosen schema.
  defp enum_type(prefix, name), do: :"#{schema(prefix)}.#{name}"

  defp schema_name(opts), do: Keyword.get(opts, :prefix) || prefix() || "public"

  # Quoted the way Ecto quotes a migration prefix, so the types and tables land in the same schema.
  defp schema(prefix) when is_binary(prefix) do
    if String.contains?(prefix, ~s(")), do: raise(ArgumentError, "bad Heron table prefix: #{inspect(prefix)}")
    ~s("#{prefix}")
  end
end
