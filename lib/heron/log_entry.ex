defmodule Heron.LogEntry do
  @moduledoc """
  A progress or error message recorded against a `Heron.Run` by `Heron.RunLog.Ecto`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Heron.Run

  @type t :: %__MODULE__{}
  @type level :: :info | :warning | :error

  @primary_key {:id, :id, autogenerate: true}
  @foreign_key_type :id
  @timestamps_opts [type: :utc_datetime_usec]

  schema "heron_log_entries" do
    field :level, Ecto.Enum, values: [:info, :warning, :error]
    field :message, :string

    belongs_to :run, Run

    timestamps(updated_at: false)
  end

  @doc false
  def changeset(struct \\ %__MODULE__{}, attrs) do
    struct
    |> cast(attrs, [:level, :message, :run_id])
    |> validate_required([:level, :message, :run_id])
    |> foreign_key_constraint(:run_id)
  end
end
