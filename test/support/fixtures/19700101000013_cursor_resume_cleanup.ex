defmodule Heron.Test.Fixtures.CursorResumeCleanup do
  @moduledoc false

  use Heron.Migration,
    description: "Test migration that resumes from cursor state and cleans up after completion",
    batch_size: 1,
    throttle_ms: 1

  alias Heron.Migration
  alias Heron.TestRepo, as: Repo

  defmodule Record do
    use Ecto.Schema

    @primary_key {:id, :integer, autogenerate: false}
    schema "datamigration_cursor_resume_cleanup_records" do
    end
  end

  @impl Migration
  def before_run(_run) do
    Repo.query!("""
    CREATE TABLE IF NOT EXISTS datamigration_cursor_resume_cleanup_records (
      id integer PRIMARY KEY
    )
    """)

    :ok
  end

  @impl Migration
  def query(_run) do
    from(r in Record, select: %{id: r.id})
  end

  @impl Migration
  def migrate_batch(_records, _run), do: :ok

  @impl Migration
  def after_run(_run) do
    Repo.query!("DROP TABLE IF EXISTS datamigration_cursor_resume_cleanup_records")
    :ok
  end
end
