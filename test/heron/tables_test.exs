defmodule Heron.TablesTest do
  use Heron.DataCase, async: true

  test "the runs table records the current table version" do
    %{rows: [[version]]} = Repo.query!("SELECT obj_description('heron_runs'::regclass, 'pg_class')")

    assert version == Integer.to_string(Heron.Tables.current_version())
  end

  test "creates the expected tables, enum types and indexes" do
    %{rows: tables} =
      Repo.query!("SELECT tablename FROM pg_tables WHERE tablename IN ('heron_runs', 'heron_log_entries')")

    %{rows: types} = Repo.query!("SELECT typname FROM pg_type WHERE typname LIKE 'heron\\_%' AND typtype = 'e'")

    %{rows: indexes} =
      Repo.query!("SELECT indexname FROM pg_indexes WHERE tablename IN ('heron_runs', 'heron_log_entries')")

    assert Enum.sort(List.flatten(tables)) == ["heron_log_entries", "heron_runs"]
    assert Enum.sort(List.flatten(types)) == ["heron_log_level", "heron_run_direction", "heron_run_status"]

    assert Enum.sort(List.flatten(indexes)) == [
             "heron_log_entries_pkey",
             "heron_log_entries_run_id_index",
             "heron_runs_migration_timestamp_index",
             "heron_runs_one_active_per_timestamp",
             "heron_runs_pkey",
             "heron_runs_status_index"
           ]
  end

  test "the schemas read Heron's tables" do
    assert Heron.Run.__schema__(:source) == "heron_runs"
    assert Heron.LogEntry.__schema__(:source) == "heron_log_entries"
  end
end
