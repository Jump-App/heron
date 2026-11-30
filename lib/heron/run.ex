defmodule Heron.Run do
  @moduledoc """
  A single run of a data migration, in one direction.

  ## Statuses

    * `:pending` - created and waiting to be counted (`finalized_at` is `nil`) or to process its first batch.
    * `:running` - processing batches.
    * `:completed` - finished successfully, or skipped via `skip?/0`.
    * `:failed` - stopped by an error. `error_message` holds the full message and `error` a classification
      that carries no record data (see `Heron.ErrorShape`).
    * `:stopped` - stopped by an operator.
    * `:preview_failed` - a failed dry run. It is not a real run and never blocks a start.

  A migration's *latest run* is its newest row that is not `:preview_failed`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Heron.LogEntry

  @type t :: %__MODULE__{}

  @type status :: :pending | :running | :completed | :failed | :stopped | :preview_failed
  @type direction :: :forward | :reverse

  @statuses [:pending, :running, :completed, :failed, :stopped, :preview_failed]
  @directions [:forward, :reverse]

  @primary_key {:id, :id, autogenerate: true}
  @foreign_key_type :id
  @timestamps_opts [type: :utc_datetime_usec]

  schema "heron_runs" do
    field :batches_processed, :integer, default: 0
    field :before_run_completed_at, :utc_datetime_usec
    field :completed_at, :utc_datetime_usec
    field :cursor, :string
    field :dependency_timestamps, {:array, :string}, default: []
    field :direction, Ecto.Enum, values: @directions, default: :forward
    field :error, :map
    field :error_message, :string
    field :finalized_at, :utc_datetime_usec
    field :metadata, :map, default: %{}
    field :origin, :map, default: %{}
    field :migration_name, :string
    field :migration_timestamp, :string
    field :oban_job_id, :integer
    field :oban_job_attempt, :integer
    field :records_baseline, :integer, default: 0
    field :records_processed, :integer, default: 0
    field :started_at, :utc_datetime_usec
    field :status, Ecto.Enum, values: @statuses, default: :pending
    field :total_count, :integer

    has_many :log_entries, LogEntry

    timestamps()
  end

  @cast_fields [
    :batches_processed,
    :before_run_completed_at,
    :completed_at,
    :cursor,
    :dependency_timestamps,
    :direction,
    :error,
    :error_message,
    :finalized_at,
    :metadata,
    :origin,
    :migration_name,
    :migration_timestamp,
    :oban_job_id,
    :oban_job_attempt,
    :records_baseline,
    :records_processed,
    :started_at,
    :status,
    :total_count
  ]

  @doc false
  def changeset(struct \\ %__MODULE__{}, attrs) do
    struct
    |> cast(attrs, @cast_fields)
    |> validate_required([:migration_name, :migration_timestamp, :status, :direction])
    |> validate_format(:migration_timestamp, ~r/^\d{14}$/)
    |> validate_number(:batches_processed, greater_than_or_equal_to: 0)
    |> validate_number(:records_baseline, greater_than_or_equal_to: 0)
    |> validate_number(:records_processed, greater_than_or_equal_to: 0)
    |> validate_number(:total_count, greater_than_or_equal_to: 0)
    |> unique_constraint(:migration_timestamp,
      name: :heron_runs_one_active_per_timestamp,
      message: "already has an active run"
    )
  end
end
