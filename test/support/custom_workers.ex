defmodule Heron.Test.CustomRunMigration do
  @moduledoc false
  use Oban.Worker, queue: :custom, max_attempts: 5

  @impl Oban.Worker
  def perform(job), do: Heron.Jobs.RunMigration.perform(job)
end

defmodule Heron.Test.CustomFinalizeRun do
  @moduledoc false
  use Oban.Worker, queue: :custom

  @impl Oban.Worker
  def perform(job), do: Heron.Jobs.FinalizeRun.perform(job)
end

defmodule Heron.Test.UniqueRunMigration do
  @moduledoc false
  use Oban.Worker, queue: :custom, unique: [period: :infinity, fields: [:worker]]

  @impl Oban.Worker
  def perform(job), do: Heron.Jobs.RunMigration.perform(job)
end
