defmodule Heron.Ownership do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Multi
  alias Heron.Config
  alias Heron.Jobs
  alias Heron.Run
  alias Heron.Runs

  @heartbeat_ms to_timeout(second: 5)

  @doc """
  Applies `attrs` only while the run is still `:pending`/`:running` and still owned by the job
  `run` was given to (its `oban_job_id`). Otherwise the current row is returned as
  `{:terminal, run}`: a Stop, failure or completion committed in the meantime, or another job now
  advances the run, so the caller should stop working on it.
  """
  @spec update_active_run(Run.t(), map()) ::
          {:ok, Run.t()} | {:terminal, Run.t()} | {:error, Ecto.Changeset.t()}
  def update_active_run(%Run{id: id, oban_job_id: owner, oban_job_attempt: attempt} = run, attrs) do
    changeset = Run.changeset(run, attrs)

    if changeset.valid? do
      repo().transact(fn ->
        case Runs.lock_run(id) do
          %Run{status: status, oban_job_id: ^owner, oban_job_attempt: ^attempt} = current
          when status in [:pending, :running] ->
            with {:ok, updated} <- current |> Run.changeset(attrs) |> repo().update() do
              {:ok, {:ok, updated}}
            end

          terminal ->
            {:ok, {:terminal, terminal}}
        end
      end)
      |> case do
        {:ok, result} -> result
        {:error, changeset} -> {:error, changeset}
      end
    else
      {:error, %{changeset | action: :update}}
    end
  end

  # A run belongs to one execution of one job: its `oban_job_id` and that job's `oban_job_attempt`.
  # It's handed on in the same transaction that enqueues the next job, with no attempt until that job
  # claims it. A worker that outlived its job (for example one Lifeline rescued) finds it no longer
  # owns the run, and so does an earlier execution of a job that was run again.

  # With `finalize: true`, a run that has already been finalized is returned as `{:finalized, run}`
  # and keeps its owner.
  @spec claim_run(term(), pos_integer(), pos_integer(), keyword()) ::
          {:ok, Run.t()}
          | {:not_owner, Run.t()}
          | {:terminal, Run.t()}
          | {:finalized, Run.t()}
          | {:error, :not_found}
  def claim_run(run_id, job_id, attempt, opts \\ []) do
    finalize? = Keyword.get(opts, :finalize, false)

    repo().transact(fn ->
      case Runs.lock_run(run_id) do
        %Run{status: :pending, finalized_at: %DateTime{}} = current when finalize? ->
          {:ok, {:finalized, current}}

        %Run{status: :running} = current when finalize? ->
          {:ok, {:finalized, current}}

        %Run{status: status, oban_job_id: owner, oban_job_attempt: owner_attempt} = current
        when status in [:pending, :running] and
               (is_nil(owner) or (owner == job_id and (is_nil(owner_attempt) or owner_attempt <= attempt))) ->
          current |> Run.changeset(%{oban_job_id: job_id, oban_job_attempt: attempt}) |> repo().update()

        %Run{status: status} = current when status in [:pending, :running] ->
          {:ok, {:not_owner, current}}

        %Run{} = terminal ->
          {:ok, {:terminal, terminal}}

        nil ->
          {:ok, {:error, :not_found}}
      end
    end)
    |> case do
      {:ok, %Run{} = run} -> {:ok, run}
      {:ok, result} -> result
      {:error, _changeset} = error -> error
    end
  end

  @spec enqueue_next_batch(Run.t(), keyword()) ::
          {:ok, Oban.Job.t()} | {:not_owner, Run.t()} | {:terminal, Run.t()} | {:error, term()}
  def enqueue_next_batch(%Run{id: id, oban_job_id: owner, oban_job_attempt: attempt} = run, opts \\ []) do
    Multi.new()
    |> Multi.run(:run, fn _repo, _changes ->
      case Runs.lock_run(id) do
        %Run{status: status, oban_job_id: ^owner, oban_job_attempt: ^attempt} = current
        when status in [:pending, :running] ->
          {:ok, current}

        %Run{status: status} = current when status in [:pending, :running] ->
          {:error, {:not_owner, current}}

        current ->
          {:error, {:terminal, current}}
      end
    end)
    |> insert_job(:job, run_job(run, Keyword.take(opts, [:schedule_in])))
    |> hand_over(fn %{job: job} -> job end)
    |> repo().transaction()
    |> case do
      {:ok, %{job: job}} -> {:ok, job}
      {:error, :run, {tag, current}, _changes} -> {tag, current}
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end

  # Jobs are inserted in the same transaction as their runs, through Heron's repo. An Oban instance
  # on another repo would never see them.
  def insert_job(multi, name, job) do
    multi
    |> Multi.run(:"#{name}_oban_repo", fn _repo, _changes ->
      with :ok <- check_oban_repo(), do: {:ok, Config.oban()}
    end)
    |> then(&Oban.insert(Config.oban(), &1, name, job))
  end

  def check_oban_repo do
    oban_repo = Oban.config(Config.oban()).repo
    if oban_repo == repo(), do: :ok, else: {:error, {:oban_repo_mismatch, oban_repo, repo()}}
  end

  def hand_over(multi, job_fun) do
    Multi.run(multi, :owner, fn _repo, %{run: run} = changes ->
      case job_fun.(changes) do
        %Oban.Job{conflict?: true} -> {:ok, run}
        %Oban.Job{id: job_id} -> run |> Run.changeset(%{oban_job_id: job_id, oban_job_attempt: nil}) |> repo().update()
      end
    end)
  end

  @doc """
  Flips a `:pending` run to `:running`. Returns `{:already_running, run}` when another
  writer got there first, or `{:terminal, run}` when the run was stopped or finished in
  the meantime, or another job now owns it (see `update_active_run/2`).
  """
  @spec mark_run_running(Run.t()) ::
          {:ok, Run.t()}
          | {:already_running, Run.t()}
          | {:terminal, Run.t()}
          | {:error, :not_found}
  def mark_run_running(%Run{id: id, oban_job_id: owner, oban_job_attempt: attempt}) do
    repo().transact(fn ->
      case Runs.lock_run(id) do
        %Run{status: :pending, oban_job_id: ^owner, oban_job_attempt: ^attempt} = current ->
          {:ok, started} =
            current
            |> Run.changeset(%{status: :running, started_at: DateTime.utc_now()})
            |> repo().update()

          {:ok, {:ok, started}}

        %Run{status: :running, oban_job_id: ^owner, oban_job_attempt: ^attempt} = current ->
          {:ok, {:already_running, current}}

        %Run{} = terminal ->
          {:ok, {:terminal, terminal}}

        nil ->
          {:ok, {:error, :not_found}}
      end
    end)
    |> then(fn {:ok, result} -> result end)
  end

  @spec heartbeat_ms() :: pos_integer()
  def heartbeat_ms, do: @heartbeat_ms

  # Refreshes an active run's `updated_at`, as long as the owner `run` names (none, when no job owns
  # it) still owns it.
  @spec touch_run(Run.t()) :: {non_neg_integer(), nil}
  def touch_run(%Run{id: run_id} = run) do
    from(r in Run, where: r.id == ^run_id and r.status in [:pending, :running])
    |> where_owned_by(run)
    |> repo().update_all(set: [updated_at: DateTime.utc_now()])
  end

  # One heartbeat for a run: refreshes it while the owner `run` names still owns it. Returns `:lost`
  # when the run was stopped or now belongs to another job execution, whatever that one has done
  # with it since, so the working process must end, and `:done` when the run finished while still
  # this owner's. A worker stops its heartbeat before handing the run on, so its own handover never
  # reads as a loss.
  @spec beat(Run.t()) :: :ok | :lost | :done
  def beat(%Run{id: run_id} = run) do
    case touch_run(run) do
      {1, _} -> :ok
      {0, _} -> lost_or_done(repo().get(Run, run_id), run)
    end
  end

  defp lost_or_done(nil, _run), do: :done
  defp lost_or_done(%Run{status: :stopped}, _run), do: :lost
  defp lost_or_done(%Run{} = current, run), do: if(same_owner?(current, run), do: :done, else: :lost)

  def same_owner?(%Run{} = a, %Run{} = b),
    do: a.oban_job_id == b.oban_job_id and a.oban_job_attempt == b.oban_job_attempt

  # Whether `run` is still active and owned by the job execution its struct names (none, for `nil`).
  @spec owned?(Run.t()) :: boolean()
  def owned?(%Run{id: id} = run) do
    from(r in Run, where: r.id == ^id and r.status in [:pending, :running])
    |> where_owned_by(run)
    |> repo().exists?()
  end

  defp where_owned_by(query, %Run{oban_job_id: job_id, oban_job_attempt: attempt}) do
    query |> where_equal(:oban_job_id, job_id) |> where_equal(:oban_job_attempt, attempt)
  end

  defp where_equal(query, field, nil), do: where(query, [r], is_nil(field(r, ^field)))
  defp where_equal(query, field, value), do: where(query, [r], field(r, ^field) == ^value)

  def with_heartbeat(run, heartbeat_ms, fun) do
    heartbeat = Heron.Heartbeat.start(fn -> beat(run) end, heartbeat_ms)

    try do
      fun.()
    after
      Heron.Heartbeat.stop(heartbeat)
    end
  end

  @spec run_job(Run.t(), keyword()) :: Ecto.Changeset.t()
  def run_job(%Run{} = run, opts \\ []), do: Jobs.new(:run_migration, %{run_id: run.id}, opts)

  defp repo, do: Config.repo()
end
