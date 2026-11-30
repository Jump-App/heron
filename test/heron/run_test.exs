defmodule Heron.RunTest do
  use Heron.DataCase, async: true

  alias Heron.Run, as: MigrationRun

  describe "changeset/2" do
    test "valid changeset with required fields" do
      changeset =
        MigrationRun.changeset(%MigrationRun{}, %{
          migration_name: "Example",
          migration_timestamp: "20260303120000"
        })

      assert changeset.valid?
    end

    test "defaults status to pending" do
      changeset =
        MigrationRun.changeset(%MigrationRun{}, %{
          migration_name: "Example",
          migration_timestamp: "20260303120000"
        })

      assert Ecto.Changeset.get_field(changeset, :status) == :pending
    end

    test "requires migration_name and migration_timestamp" do
      changeset = MigrationRun.changeset(%MigrationRun{}, %{})

      refute changeset.valid?
      assert "can't be blank" in errors_on(changeset).migration_name
      assert "can't be blank" in errors_on(changeset).migration_timestamp
    end

    test "validates status enum values" do
      for status <- [:pending, :running, :completed, :failed, :stopped] do
        changeset =
          MigrationRun.changeset(%MigrationRun{}, %{
            migration_name: "Test",
            migration_timestamp: "20260101000000",
            status: status
          })

        assert changeset.valid?, "#{status} should be valid"
      end
    end

    test "rejects invalid status values" do
      changeset =
        MigrationRun.changeset(%MigrationRun{}, %{
          migration_name: "Test",
          migration_timestamp: "20260101000000",
          status: :invalid
        })

      refute changeset.valid?
      assert "is invalid" in errors_on(changeset).status
    end

    test "rejects malformed migration_timestamp" do
      for bad_ts <- ["abc", "1234", "2026030312000X", "202603031200001"] do
        changeset =
          MigrationRun.changeset(%MigrationRun{}, %{
            migration_name: "Test",
            migration_timestamp: bad_ts
          })

        refute changeset.valid?, "#{bad_ts} should be rejected"
        assert "has invalid format" in errors_on(changeset).migration_timestamp
      end
    end

    test "rejects negative counter values" do
      changeset =
        MigrationRun.changeset(%MigrationRun{}, %{
          migration_name: "Test",
          migration_timestamp: "20260101000000",
          batches_processed: -1,
          records_processed: -5
        })

      refute changeset.valid?
      assert errors_on(changeset).batches_processed
      assert errors_on(changeset).records_processed
    end
  end
end
