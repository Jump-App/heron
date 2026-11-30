defmodule Heron.ObanRepoTest do
  # Points Heron at another Oban instance for the whole VM.
  use Heron.DataCase, async: false

  alias Heron.Test.Fixtures.Noop

  defmodule OtherRepo do
    use Ecto.Repo, otp_app: :heron, adapter: Ecto.Adapters.Postgres
  end

  setup do
    repo_config =
      Keyword.merge(Application.fetch_env!(:heron, Heron.TestRepo), pool: DBConnection.ConnectionPool, pool_size: 1)

    start_supervised!({OtherRepo, repo_config})
    start_supervised!({Oban, name: Heron.ObanRepoTest.Oban, repo: OtherRepo, testing: :manual})
    put_heron_env(:oban, Heron.ObanRepoTest.Oban)
    :ok
  end

  test "a start is refused before it creates a run" do
    assert Heron.start(Noop) == {:error, {:oban_repo_mismatch, OtherRepo, Heron.TestRepo}}
    assert Heron.latest_run_for_timestamp(Noop.__migration_timestamp__()) == nil
  end

  test "enqueueing a job is refused" do
    {:ok, run} = Heron.begin_migration(Noop)

    assert Heron.enqueue_finalize(run) == {:error, {:oban_repo_mismatch, OtherRepo, Heron.TestRepo}}
    assert Heron.get_run(run.id).oban_job_id == nil
  end
end
