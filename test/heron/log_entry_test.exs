defmodule Heron.LogEntryTest do
  use Heron.DataCase, async: true

  alias Heron.LogEntry
  alias Heron.Run, as: MigrationRun

  describe "changeset/2" do
    test "valid changeset with required fields" do
      run = create(MigrationRun)

      changeset =
        LogEntry.changeset(%LogEntry{}, %{
          level: :info,
          message: "Processing batch 1",
          run_id: run.id
        })

      assert changeset.valid?
    end

    test "requires level, message, and run_id" do
      changeset = LogEntry.changeset(%LogEntry{}, %{})

      refute changeset.valid?
      assert "can't be blank" in errors_on(changeset).level
      assert "can't be blank" in errors_on(changeset).message
      assert "can't be blank" in errors_on(changeset).run_id
    end

    test "validates level enum values" do
      run = create(MigrationRun)

      for level <- [:info, :warning, :error] do
        changeset =
          LogEntry.changeset(%LogEntry{}, %{
            level: level,
            message: "test",
            run_id: run.id
          })

        assert changeset.valid?, "#{level} should be valid"
      end
    end

    test "rejects invalid level values" do
      run = create(MigrationRun)

      changeset =
        LogEntry.changeset(%LogEntry{}, %{
          level: :debug,
          message: "test",
          run_id: run.id
        })

      refute changeset.valid?
      assert "is invalid" in errors_on(changeset).level
    end
  end
end
